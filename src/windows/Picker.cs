// A nonactivating control keeps keyboard focus in Orca's editor. The preview
// only sees the mode and provider, never the prompt or any assistant output.
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

class Overlay : Form
{
    protected static readonly Color Ink = Color.FromArgb(29,38,49);
    protected static readonly Color Dim = Color.FromArgb(92,106,123);
    protected static readonly Color Blue = CrossLinks.Codex;
    protected static readonly Color Teal = CrossLinks.Antigravity;
    protected static readonly Color Violet = Color.FromArgb(116,68,193);
    protected static readonly Color Edge = Color.FromArgb(213,220,229);
    protected static readonly Color[] Tints = {Dim,Blue,Teal,Violet};
    public float ScaleFactor=1f;
    public Overlay() {
        FormBorderStyle=FormBorderStyle.None; StartPosition=FormStartPosition.Manual;
        AutoScaleMode=AutoScaleMode.None; BackColor=Color.White;
        ShowInTaskbar=false; TopMost=true; DoubleBuffered=true; Cursor=Cursors.Hand;
    }
    protected override bool ShowWithoutActivation {get{return true;}}
    protected override CreateParams CreateParams {
        get { var p=base.CreateParams; p.ExStyle|=0x08000080; return p; }
    }
    protected override void WndProc(ref Message m) {
        if(m.Msg==0x0021){m.Result=(IntPtr)3;return;}
        base.WndProc(ref m);
    }
    public static Rectangle Fit(Rectangle r,Rectangle screen) {
        r.X=Math.Max(screen.Left,Math.Min(screen.Right-r.Width,r.Left));
        r.Y=Math.Max(screen.Top,Math.Min(screen.Bottom-r.Height,r.Top));
        return r;
    }
    public int Px(int dip){return (int)Math.Round(dip*ScaleFactor);}
    protected override void OnPaint(PaintEventArgs e) {
        var g=e.Graphics;
        g.SmoothingMode=SmoothingMode.AntiAlias;
        g.TextRenderingHint=TextRenderingHint.ClearTypeGridFit;
        g.ScaleTransform(ScaleFactor,ScaleFactor);
        float w=ClientSize.Width/ScaleFactor, h=ClientSize.Height/ScaleFactor;
        Draw(g,w,h);
        using(var p=new Pen(Edge))g.DrawRectangle(p,.5f,.5f,w-1,h-1);
    }
    protected virtual void Draw(Graphics g,float w,float h){}
    protected static void Box(Graphics g,float x,float y,float w,float h,Color c) {
        using(var b=new SolidBrush(Color.FromArgb(17,c)))g.FillRectangle(b,x,y,w,h);
        using(var p=new Pen(Color.FromArgb(50,c)))g.DrawRectangle(p,x,y,w,h);
    }
    protected static void Label(Graphics g,string text,float x,float y,float w,float h,
                                Color color,float size=13,bool bold=false,bool centered=false) {
        using(var font=new Font("Microsoft YaHei UI",size,bold?FontStyle.Bold:FontStyle.Regular,GraphicsUnit.Pixel))
        using(var brush=new SolidBrush(color))
        using(var fmt=new StringFormat{LineAlignment=StringAlignment.Center,
            Alignment=centered?StringAlignment.Center:StringAlignment.Near,Trimming=StringTrimming.EllipsisCharacter,
            FormatFlags=StringFormatFlags.NoWrap})
            g.DrawString(text,font,brush,new RectangleF(x,y,w,h),fmt);
    }
}

sealed class Chip : Overlay {
    public string Mode="normal";
    public bool Busy;
    protected override void Draw(Graphics g,float w,float h) {
        int i=Math.Max(0,Array.IndexOf(Modes.Keys,Mode));
        Color tone=i==0 && Busy ? Teal:Tints[i];
        Box(g,0,0,w,h,tone);
        string[] names={"双审","协作","深审","交叉"};
        Label(g,w<73 || i==0 ? names[i]+(w>55?" ▾":""):Modes.Names[i]+" ▾",0,0,w,h,tone,13,true,true);
    }
}

// One set of paths for the scaled preview and the physical-pixel history
// canvas. Both endpoints are vertical, including at the two distinct joins.
static class CrossLinks
{
    public const int BranchGap=32, SwapGap=54;
    public static readonly Color Codex=Color.FromArgb(66,85,207);
    public static readonly Color Antigravity=Color.FromArgb(8,124,105);

    static void Arrow(Graphics g, float scale, float x, float y, float tx, float ty,
                      string actor, bool sent, bool bridge)
    {
        Color color=actor=="agy" ? Antigravity : Codex;
        float end=ty-5*scale, depth=end-y;
        if(depth<=0)return;
        using(var path=new GraphicsPath())
        using(var pen=new Pen(Color.FromArgb(sent?214:94,color),1.75f*scale)) {
            pen.StartCap=pen.EndCap=LineCap.Round;
            pen.LineJoin=LineJoin.Round;
            // Mirrored cubics have the same tangent at the crossover. Keep it
            // steep enough to distinguish the two paths even in a wide window.
            float mx=(x+tx)/2, my=(y+end)/2;
            float dx=Math.Sign(tx-x)*Math.Min(Math.Abs(tx-x)*.19f,28*scale);
            float dy=depth*.35f, shoulder=depth*.44f;
            path.AddBezier(x,y,x,y+shoulder,mx-dx,my-dy,mx,my);
            path.AddBezier(mx,my,mx+dx,my+dy,tx,end-shoulder,tx,end);
            path.AddLine(tx,end,tx,ty);
            if(bridge)using(var white=new Pen(Color.White,5.8f*scale))g.DrawPath(white,path);
            if(!sent)pen.DashStyle=DashStyle.Dash;
            g.DrawPath(pen,path);
            pen.DashStyle=DashStyle.Solid;
            float wing=3.4f*scale;
            g.DrawLines(pen,new[]{new PointF(tx-wing,ty-wing),new PointF(tx,ty),
                                  new PointF(tx+wing,ty-wing)});
        }
    }

    public static void Draw(Graphics g, float scale, float top, float bottom, float left, float right,
                            bool fromPair, bool toPair, bool sentLeft=true, bool sentRight=true,
                            string actorLeft="codex", string actorRight="agy")
    {
        float mid=(left+right)/2, y=top+3*scale, ty=bottom-3*scale;
        if(fromPair && toPair) {
            // The solid path goes over a pending one. Leave a white break in
            // the path underneath, so the crossing never reads as a junction.
            bool leftAbove=sentLeft && !sentRight;
            if(!leftAbove)Arrow(g,scale,left,y,right,ty,actorLeft,sentLeft,false);
            Arrow(g,scale,right,y,left,ty,actorRight,sentRight,!leftAbove);
            if(leftAbove)Arrow(g,scale,left,y,right,ty,actorLeft,true,true);
            if(right-left>=138*scale && bottom-top>=50*scale) {
                using(var font=new Font("Microsoft YaHei UI",11*scale,FontStyle.Regular,GraphicsUnit.Pixel))
                using(var ink=new SolidBrush(Color.FromArgb(92,106,123)))
                using(var fmt=new StringFormat{Alignment=StringAlignment.Center,
                    LineAlignment=StringAlignment.Center,FormatFlags=StringFormatFlags.NoWrap})
                    g.DrawString("交换初稿",font,ink,new RectangleF(mid-32*scale,top,64*scale,15*scale),fmt);
            }
        } else if(toPair) {
            Arrow(g,scale,mid-5*scale,y,left,ty,actorLeft,sentLeft,false);
            Arrow(g,scale,mid+5*scale,y,right,ty,actorRight,sentRight,false);
        } else {
            Arrow(g,scale,left,y,mid-10*scale,ty,actorLeft,sentLeft,false);
            Arrow(g,scale,right,y,mid+10*scale,ty,actorRight,sentRight,false);
        }
    }
}

sealed class Preview : Overlay {
    public int Mode;
    public string Lead;
    const int DraftTop=62+CrossLinks.BranchGap, ReviewTop=DraftTop+50+CrossLinks.SwapGap;
    const int AnswerTop=ReviewTop+50+CrossLinks.BranchGap;
    static readonly int[] Heights={166,276,331,AnswerTop+82};
    public int PanelHeight {get{return Heights[Mode];}}
    static void Arrow(Graphics g,int x,int y,int x2,int y2){
        using(var pen=new Pen(Dim,1.4f))
        using(var cap=new AdjustableArrowCap(4,4,false)){
            pen.CustomEndCap=cap;g.DrawLine(pen,x,y,x2,y2);
        }
    }
    static void Node(Graphics g,string actor,string action,int x,int y,bool half=false) {
        Color tone=actor=="Codex" ? Blue : actor=="反重力" ? Teal : Dim;
        if(half) {
            Box(g,x,y,136,50,tone);
            Label(g,actor,x,y+2,136,23,tone,13,true,true);
            Label(g,action,x,y+23,136,23,Ink,12,false,true);
        } else {
            Box(g,x,y,284,37,tone);
            Label(g,actor,x+14,y,78,37,tone,13,true);
            Label(g,action,x+95,y,180,37,Ink);
        }
    }
    protected override void Draw(Graphics g,float w,float h) {
        Label(g,Modes.Names[Mode],15,4,180,34,Tints[Mode],15,true);
        Label(g,"流程预览",244,4,63,34,Dim,12);
        Label(g,"你提交问题",0,40,w,22,Dim,13,false,true);
        string lead=Lead=="agy"?"反重力":Lead=="codex"?"Codex":"主助手";
        string peer=Lead=="agy"?"Codex":Lead=="codex"?"反重力":"另一方";
        if(Mode==3){
            CrossLinks.Draw(g,1,62,DraftTop,83,231,false,true);
            CrossLinks.Draw(g,1,DraftTop+50,ReviewTop,83,231,true,true);
            CrossLinks.Draw(g,1,ReviewTop+50,AnswerTop,83,231,true,false);
            Node(g,"Codex","独立出稿",15,DraftTop,true);
            Node(g,"反重力","独立出稿",163,DraftTop,true);
            Node(g,"Codex","审查反重力的稿件",15,ReviewTop,true);
            Node(g,"反重力","审查 Codex 的稿件",163,ReviewTop,true);
            Node(g,lead,"汇总双方意见并答复",15,AnswerTop);
        }else{
            var actors=new[]{new[]{lead},new[]{lead,peer,lead},new[]{peer,lead,peer,lead}}[Mode];
            var steps=new[]{new[]{"直接答复"},new[]{"准备方案","检查方案和证据","核实意见并答复"},
                           new[]{"独立分析","准备方案","第二轮复核","核实意见并答复"}}[Mode];
            for(int i=0;i<actors.Length;i++){
                int y=81+55*i;
                Arrow(g,157,y-16,157,y-3);
                Node(g,actors[i],steps[i],15,y);
            }
        }
        string[] counts={"不额外调用模型","额外调用 1 次","额外调用 2 次","双方各调用 2 次"};
        Label(g,counts[Mode],0,h-35,w,24,Dim,12,false,true);
    }
}

sealed class Picker : Overlay {
    readonly Preview preview=new Preview();
    readonly Timer delay=new Timer{Interval=180};
    public Action<string> Choose;
    public Action OpenHistory;
    public bool Manual;
    public string Lead,Mode,Notice;
    int hot=-1;
    public Picker(){
        delay.Tick+=delegate {delay.Stop();ShowPreview();};
        VisibleChanged+=delegate {if(!Visible)ClearHover();};
        MouseLeave+=delegate {ClearHover();};
    }
    public void Open(Rectangle target,float scale,Anchor current,bool manual){
        ClearHover();ScaleFactor=scale;Lead=current==null?null:current.Lead;
        Mode=current==null?null:current.Mode;Manual=manual;Notice="";
        var desk=Screen.FromRectangle(target).WorkingArea;
        int width=Px(354),height=Px(321);
        int top=target.Top-height-Px(7);
        if(top<desk.Top)top=target.Bottom+Px(7);
        Bounds=Fit(new Rectangle(target.Left,top,width,height),desk);
        Invalidate(); Show();
    }
    int At(Point pt){
        float y=pt.Y/ScaleFactor;
        if(!ClientRectangle.Contains(pt)||y<40||y>=280)return -1;
        return (int)((y-40)/60);
    }
    void ClearHover(){
        hot=-1; delay.Stop();preview.Hide();Invalidate();
    }
    void ShowPreview(){
        if(!Visible||hot<0||At(PointToClient(Cursor.Position))!=hot)return;
        preview.ScaleFactor=ScaleFactor;preview.Mode=hot;preview.Lead=Lead;
        Rectangle desk=Screen.FromControl(this).WorkingArea;
        int w=Px(314),h=Px(preview.PanelHeight),d=Px(7);
        foreach(var pt in new[]{new Point(Right+d,Top),new Point(Left-w-d,Top),
                               new Point(Left,Top-h-d),new Point(Left,Bottom+d)}){
            var r=Fit(new Rectangle(pt,new Size(w,h)),desk);
            if(!desk.Contains(r)||r.IntersectsWith(Bounds))continue;
            preview.Bounds=r;preview.Invalidate();preview.Show();return;
        }
    }
    protected override void OnMouseMove(MouseEventArgs e){
        int row=At(e.Location);
        if(hot==row)return;
        ClearHover(); hot=row; if(row>=0)delay.Start();
    }
    protected override void OnMouseClick(MouseEventArgs e){
        if(e.Button!=MouseButtons.Left)return;
        int row=At(e.Location);
        if(row>=0){ClearHover();Choose(Modes.Keys[row]);}
        else if(e.Y>Px(280)&&e.X>Px(271))OpenHistory();
    }
    protected override void Draw(Graphics g,float w,float h){
        string who=Lead=="codex"?"Codex":Lead=="agy"?"反重力":"主助手";
        string peer=Lead=="codex"?"反重力":Lead=="agy"?"Codex":"另一方";
        string[] detail={Manual?"手动移除草稿开头的双审标记":"只用当前助手，关闭本轮审查",
            who+" 先做，"+peer+" 检查结果",peer+" 先分析，"+who+" 拟方案，"+peer+" 再复核",
            "双方独立出稿，交换互审，"+who+" 汇总"};
        Label(g,Manual?"复制本轮标记":"本轮模式",16,2,200,36,Ink,15,true);
        Label(g,"悬停预览流程",253,2,100,36,Dim,12);
        for(int i=0;i<4;i++){
            int top=40+i*60;bool selected=Mode==Modes.Keys[i];
            if(selected||hot==i)Box(g,8,top+1,w-16,57,Tints[i]);
            Label(g,"0"+(i+1),18,top+1,30,54,Tints[i],13,true);
            Label(g,Modes.Names[i],51,top+2,212,27,Ink,14,true);
            Label(g,detail[i],51,top+26,w-59,26,Dim,12);
            if(Manual&&i>0)Label(g,"复制",300,top+2,39,27,Teal,12);
            else if(selected)Label(g,"✓",313,top+2,30,27,Blue,15,true);
        }
        g.DrawLine(Pens.LightGray,14,281,w-14,281);
        Label(g,String.IsNullOrEmpty(Notice)?(Manual?"复制后手动粘贴到问题开头":"仅本轮生效，发送后恢复普通"):Notice,
              14,282,253,36,String.IsNullOrEmpty(Notice)?Dim:Teal,12);
        Label(g,"审查流程 ›",273,282,80,36,Teal,12,true);
    }
    protected override void Dispose(bool disposing) {
        if(disposing){delay.Dispose();preview.Dispose();}
        base.Dispose(disposing);
    }
}
