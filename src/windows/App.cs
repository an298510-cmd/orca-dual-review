using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Timer=System.Windows.Forms.Timer;

// The Orca worker controls lifetime via stdin. A separate read-only Python
// monitor serves snapshots. Selecting a mode never starts the review CLI.
sealed class Desktop : ApplicationContext {
    readonly Chip chip=new Chip();
    readonly Picker picker=new Picker();
    readonly History history=new History();
    readonly Timer locate=new Timer{Interval=370};
    readonly Timer poll=new Timer{Interval=950};
    readonly StreamWriter status=new StreamWriter(Console.OpenStandardOutput(),new UTF8Encoding(false)){AutoFlush=true};
    Process monitor;
    Anchor anchor;
    string last="";
    bool finding,editing,restore,requested,full;
    volatile bool closing;
    int tick;
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();

    public Desktop(){
        chip.Text="双审"; picker.Text="本轮模式";
        chip.Handle.ToInt64();
        history.TopMost=true;
        chip.Click+=delegate{
            if(picker.Visible){picker.Hide();return;}
            if(anchor==null||!Anchor.IsOrcaForeground())return;
            history.Hide();
            picker.Open(chip.Bounds,chip.ScaleFactor,anchor,false);
        };
        picker.Choose=Choose;
        picker.OpenHistory=ShowHistory;
        history.PickRequested+=delegate{
            if(picker.Visible){picker.Hide();return;}
            var area=history.RectangleToScreen(history.ClientRectangle);
            float scale=Math.Max(96u,GetDpiForWindow(history.Handle))/96f;
            picker.Open(new Rectangle(area.Left+12,area.Top+15,1,25),scale,null,true);
        };
        history.VisibleChanged+=delegate{if(!history.Visible&&picker.Manual)picker.Hide();};
        locate.Tick+=delegate{Tick();};
        poll.Tick+=delegate{Poll();};
        locate.Start();poll.Start();
        Background(delegate{
            using(var stream=new StreamReader(Console.OpenStandardInput(),Encoding.UTF8)){
                string line;
                while((line=stream.ReadLine())!=null)if(line=="history")Post(ShowHistory);
            }
            Post(delegate{ExitThread();});
        });
        Poll();
    }

    void Background(Action work){
        var thread=new Thread(new ThreadStart(delegate{
            try{work();}catch(Exception){Post(delegate{Signal("offline");});}
        })){IsBackground=true};
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
    }
    void Post(Action action){
        if(closing)return;
        try {chip.BeginInvoke(new Action(delegate{if(!closing)action();}));}
        catch(InvalidOperationException){}
    }
    void Signal(string text){
        if(text==last)return;
        last=text;
        chip.Busy=text!="ready"&&text!="error"&&text!="offline";
        chip.Invalidate();
        try{status.WriteLine(text);}catch(IOException){ExitThread();}
    }
    void ShowHistory(){
        picker.Hide();
        Rectangle near=chip.Visible ? chip.Bounds : new Rectangle(Cursor.Position,Size.Empty);
        var desk=Screen.FromRectangle(near).WorkingArea;
        if(!history.Visible){
            history.Size=new Size(Math.Min(history.Width,desk.Width),Math.Min(history.Height,desk.Height));
            history.Location=Overlay.Fit(new Rectangle(near.Left,near.Top-history.Height-8,history.Width,history.Height),desk).Location;
            history.Show();
        }
        history.Activate();Poll();
    }
    void SetNotice(string text){picker.Notice=text;picker.Invalidate();}
    void Choose(string mode){
        if(editing)return;
        if(picker.Manual){
            if(mode=="normal"){SetNotice("请手动移除问题开头的标记");return;}
            // The user explicitly selected a row labelled Copy. Never read clipboard.
            try{Clipboard.SetText(Modes.Prefix(mode));SetNotice("已复制，请粘贴到问题开头");}
            catch(ExternalException){SetNotice("剪贴板繁忙，请稍后重试");}
            return;
        }
        var current=anchor;
        if(current==null||!Anchor.IsOrcaForeground()){picker.Hide();return;}
        editing=true;
        Background(delegate{
            bool ok=current.Apply(mode);
            Post(delegate{
                editing=false;
                if(ok)picker.Hide();
                else{
                    picker.Manual=true;
                    SetNotice("核对原草稿后，可点击复制标记");
                }
                Tick();
            });
        });
    }
    void Tick(){
        bool front=Anchor.IsOrcaForeground();
        bool ours=history.Visible && history.ContainsFocus;
        if(!front&&!ours){
            if(history.Visible){restore=history.Pinned;history.Hide();}
            chip.Hide();picker.Hide();anchor=null;return;
        }
        if((GetAsyncKeyState(27)&0x8000)!=0)picker.Hide();
        if(picker.Visible && (GetAsyncKeyState(1)&0x8000)!=0 &&
            !chip.Bounds.Contains(Cursor.Position)&&!picker.Bounds.Contains(Cursor.Position))picker.Hide();
        if(!front){chip.Hide();anchor=null;return;}
        if(restore){restore=false;history.Show();}
        if(finding||editing)return;
        finding=true;
        Background(delegate{
            var next=Anchor.Find();
            Post(delegate{
                finding=false;
                if(editing||!Anchor.IsOrcaForeground())return;
                if(next==null){
                    if(!picker.Manual)picker.Hide();
                    chip.Hide();anchor=null;return;
                }
                if(!picker.Manual && picker.Visible &&
                   (!next.SameTarget(anchor)||next.Frame!=anchor.Frame||next.Mode!=anchor.Mode))picker.Hide();
                // Freeze the exact draft snapshot displayed when the menu opened.
                if(!picker.Visible||picker.Manual)anchor=next;
                chip.ScaleFactor=Math.Max(96u,GetDpiForWindow(GetForegroundWindow()))/96f;
                chip.Bounds=next.Frame;
                chip.Mode=next.Mode;chip.Invalidate();
                if(!chip.Visible)chip.Show();
            });
        });
    }
    void Poll(){
        if(requested||closing)return;
        try{
            if(monitor==null||monitor.HasExited){
                if(monitor!=null)monitor.Dispose();
                monitor=Process.Start(new ProcessStartInfo(Paths.Python,
                    "-IB -X utf8 \""+Path.Combine(Paths.Source,"progress.py")+"\""){
                    WorkingDirectory=Paths.Source,UseShellExecute=false,CreateNoWindow=true,
                    RedirectStandardInput=true,RedirectStandardOutput=true,StandardOutputEncoding=Encoding.UTF8
                });
            }
            if(!history.Visible&&last=="ready"&&++tick%3!=0)return;
            full=history.Visible;requested=true;
            var reader=monitor.StandardOutput;
            monitor.StandardInput.WriteLine(full?"poll":"status");
            monitor.StandardInput.Flush();
            Background(delegate{
                string line=null;
                try{line=reader.ReadLine();}catch(IOException){}
                Post(delegate{
                    requested=false;
                    if(line==null||line.Length>4194304){Signal("offline");return;}
                    var match=Regex.Match(line,"^\\{\"status\":\"([a-z-]+)\"");
                    if(!match.Success){Signal("offline");return;}
                    Signal(match.Groups[1].Value);
                    if(full&&history.Visible)history.Render(line);
                    if(!full&&history.Visible)Poll();
                });
            });
        }catch(Exception){requested=false;Signal("offline");}
    }
    protected override void ExitThreadCore(){
        closing=true;locate.Stop();poll.Stop();
        try {if(monitor!=null)monitor.StandardInput.Close();}catch(Exception){}
        if(monitor!=null)monitor.Dispose();
        picker.Dispose();chip.Dispose();history.Dispose();locate.Dispose();poll.Dispose();
        base.ExitThreadCore();
    }
    static void Check(bool ok){if(!ok)throw new InvalidDataException("Windows UI check");}
    static bool HasLink(Bitmap frame,int x,int y,bool blue){
        for(int i=x-3;i<=x+3;i++)for(int k=y-2;k<=y+2;k++){
            Color c=frame.GetPixel(i,k);
            if(blue ? c.B-c.G>55 : c.G-c.R>55)return true;
        }
        return false;
    }
    static void TestRoutes(){
        // Both colors must arrive in the opposite column, at every DPI.
        foreach(float scale in new[]{1f,1.25f,1.5f,2f}){
            int left=(int)(83*scale),right=(int)(231*scale);
            int bottom=(int)(CrossLinks.SwapGap*scale);
            using(var image=new Bitmap((int)(314*scale),bottom))
            using(var g=Graphics.FromImage(image)){
                g.Clear(Color.White);
                g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                CrossLinks.Draw(g,scale,0,bottom,left,right,true,true);
                int edge=(int)(5*scale);
                Check(HasLink(image,left,edge,true) && HasLink(image,right,edge,false));
                Check(HasLink(image,left,bottom-edge,false) && HasLink(image,right,bottom-edge,true));
            }
        }
    }
    static void SelfTest(bool render){
        foreach(string key in Modes.Keys){
            string draft="🌱 方案  A\n第二行";
            var marker=Modes.Prefix(key);
            Check(Modes.Detect(marker+draft)==key);
            Check(Modes.Strip(marker.Replace(' ','\u00a0')+draft)==draft);
            Check(Modes.Detect(draft+marker)=="normal");
        }
        if(!render)return;
        History.Test();
        TestRoutes();
        using(var preview=new Preview()){
            for(int i=0;i<4;i++){
                preview.Mode=i;preview.Lead="codex";preview.ClientSize=new Size(314,preview.PanelHeight);
                using(var shot=new Bitmap(preview.Width,preview.Height)){
                    preview.DrawToBitmap(shot,preview.ClientRectangle);
                    Check(shot.GetPixel(0,0).ToArgb()!=Color.Transparent.ToArgb());
                }
            }
        }
    }
    [STAThread]
    static void Main(string[] args){
        SetProcessDpiAwarenessContext(new IntPtr(-4));
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        if(args.Length==1&&(args[0]=="--test"||args[0]=="--smoke")){
            SelfTest(args[0]=="--smoke");return;
        }
        using(var context=new Desktop())Application.Run(context);
    }
}
