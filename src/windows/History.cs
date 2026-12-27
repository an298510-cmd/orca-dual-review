// Windows history and live flow. The parent passes local snapshots on the UI
// thread. No journal, network, clipboard or process access in this window.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public sealed class History : Form
{
    public sealed class Step
    {
        public int row { get; set; }
        public string title { get; set; }
        public string actor { get; set; }
        public string state { get; set; }
        public string time { get; set; }
        public string duration { get; set; }
        public string text { get; set; }
    }

    public sealed class Run
    {
        public string id { get; set; }
        public string mode { get; set; }
        public string lead { get; set; }
        public string time { get; set; }
        public string duration { get; set; }
        public string state { get; set; }
        public bool active { get; set; }
        public bool failed { get; set; }
        public Step[] nodes { get; set; }
    }

    public sealed class Snapshot
    {
        public string status { get; set; }
        public Run[] runs { get; set; }
    }

    static readonly Color Jade = CrossLinks.Antigravity;
    static readonly Color Indigo = CrossLinks.Codex;
    static readonly Color Amber = Color.FromArgb(173, 76, 17);
    static readonly Color Ink = Color.FromArgb(31, 41, 52);
    static readonly Color Muted = Color.FromArgb(90, 105, 119);
    const string Hint = "单击节点展开详情";
    const string EmptyMessage = "还没有双审记录\r\n\r\n选择模式后，在 Orca 里发送问题。\r\n主助手启动双审后，进度会显示在这里。";

    readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 4194304, RecursionLimit = 12 };
    readonly ComboBox recent = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList,
        MaxDropDownItems = 15, IntegralHeight = true, AccessibleName = "最近 15 轮审查" };
    readonly CheckBox pin = new CheckBox { Text = "固定", AccessibleName = "固定面板" };
    readonly Button latest = new Button { Text = "最新", AccessibleName = "跟随最新进度" };
    readonly Button pick = new Button { Text = "选择模式" };
    readonly Label meta = new Label { AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft };
    readonly Label stage = new Label { AutoEllipsis = true, TextAlign = ContentAlignment.MiddleRight };
    readonly Label empty = new Label { TextAlign = ContentAlignment.MiddleCenter, ForeColor = Muted };
    readonly Label hint = new Label { Text = Hint, AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft };
    readonly Button collapse = new Button { Text = "收起", Visible = false };
    readonly TextBox details = new TextBox { Multiline = true, ReadOnly = true, WordWrap = true,
        ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.None, BackColor = Color.White,
        ForeColor = Ink, Visible = false, AccessibleName = "节点详情" };
    readonly Panel viewport = new Panel { AutoScroll = true, BackColor = Color.White };
    readonly FlowCanvas flow = new FlowCanvas();
    readonly List<Card> cards = new List<Card>();
    Run[] runs = new Run[0];
    Run current;
    bool follow = true;
    int expanded = -1;
    float unit = 1;
    Font body, bold, small;
    string lastSnapshot;

    public event Action PickRequested;
    public bool Pinned { get { return pin.Checked; } }

    public History()
    {
        Text = "双审流程 · 历史记录";
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.SizableToolWindow;
        MaximizeBox = MinimizeBox = false;
        AutoScaleMode = AutoScaleMode.None;
        DoubleBuffered = true;
        BackColor = Color.White;
        ForeColor = Ink;
        viewport.Controls.Add(flow);
        Controls.AddRange(new Control[] { recent, latest, pin, pick, meta, stage, viewport, empty,
                                         hint, collapse, details });
        flow.OwnerWindow = this;
        foreach (Button b in new[] { latest, pick, collapse })
        {
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderSize = 0;
            b.ForeColor = Jade;
            b.BackColor = Wash(Jade, 8);
            b.Cursor = Cursors.Hand;
        }
        pick.BackColor = Jade;
        pick.ForeColor = Color.White;
        meta.ForeColor = hint.ForeColor = Muted;
        recent.SelectionChangeCommitted += delegate { Choose(recent.SelectedIndex); };
        latest.Click += delegate { follow = true; RefreshSelection(); };
        pick.Click += delegate { Action f = PickRequested; if (f != null) f(); };
        collapse.Click += delegate { Expand(-1); };
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) SetScale(g.DpiX);
        Rectangle area = SystemInformation.WorkingArea;
        ClientSize = new Size(Math.Min(Px(514), Math.Max(1, area.Width - Px(28))),
                              Math.Min(Px(620), Math.Max(1, area.Height - Px(60))));
        RefreshSelection();
    }

    int Px(int n) { return (int)Math.Round(unit * n); }

    void SetScale(float dpi)
    {
        unit = Math.Max(0.75f, Math.Min(6f, dpi / 96f));
        Font a = body, b = bold, c = small;
        body = new Font("Microsoft YaHei UI", 13 * unit, FontStyle.Regular, GraphicsUnit.Pixel);
        bold = new Font(body, FontStyle.Bold);
        small = new Font(body.FontFamily, 12 * unit, FontStyle.Regular, GraphicsUnit.Pixel);
        Font = body;
        stage.Font = pick.Font = bold;
        hint.Font = meta.Font = small;
        if (a != null) { a.Dispose(); b.Dispose(); c.Dispose(); }
        MinimumSize = new Size(Px(415), Px(355));
        recent.DropDownWidth = Math.Min(Px(620), Screen.FromControl(this).WorkingArea.Width);
        LayoutFlow(false);
    }

    protected override void WndProc(ref Message m)
    {
        base.WndProc(ref m);
        if (m.Msg == 0x02E0 && body != null) // WM_DPICHANGED
            SetScale((int)(m.WParam.ToInt64() & 0xffff));
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (disposing && body != null)
        {
            body.Dispose(); bold.Dispose(); small.Dispose();
            body = null;
        }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            pin.Checked = false;
            Hide();
        }
        base.OnFormClosing(e);
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == Keys.Escape && !recent.DroppedDown)
        {
            if (expanded >= 0) Expand(-1);
            else Close();
            return true;
        }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    static string Actor(string actor)
    {
        return actor == "codex" ? "Codex" : actor == "agy" ? "反重力" : actor == "user" ? "你" : "系统";
    }

    static string Mode(string mode)
    {
        return mode == "cross" ? "交叉会审" : mode == "deep" ? "深度会审" : "双人协作";
    }

    static string Summary(string text)
    {
        string plain = (text ?? "").Replace("**", "").Replace("`", "").Trim();
        foreach (string line in plain.Split('\n'))
        {
            string part = line.Trim();
            if (part.Length > 0 && !part.StartsWith("#")) return part;
        }
        return plain.Replace("\r", "").Replace('\n', ' ');
    }

    static bool Valid(Run run)
    {
        return run != null && !String.IsNullOrEmpty(run.id) && run.nodes != null &&
            run.nodes.Length > 0 && run.nodes.Length <= 6 &&
            run.nodes.All(n => n != null && n.row >= 0 && n.row < 6) &&
            run.nodes.GroupBy(n => n.row).All(row => row.Count() <= 2);
    }

    public void Render(string value)
    {
        // Never disrupt the open drop-down, text selection or scroll thumb on
        // a clock tick. The next poll picks up changes after the list closes.
        if (IsDisposed || recent.DroppedDown || value == lastSnapshot) return;
        Snapshot snapshot = null;
        try { snapshot = json.Deserialize<Snapshot>(value); }
        catch (ArgumentException) { }
        catch (InvalidOperationException) { }
        catch (FormatException) { }
        catch (OverflowException) { }
        lastSnapshot = value;
        runs = snapshot != null && snapshot.runs != null
            ? snapshot.runs.Where(Valid).Take(15).ToArray() : new Run[0];
        empty.Text = snapshot == null || (runs.Length == 0 && snapshot.status == "error")
            ? "暂时无法读取审查记录，正在重试。" : EmptyMessage;
        var labels = runs.Select(r => r.time + " · " + Mode(r.mode) + " · " +
            r.state + " · " + Summary(r.nodes[0].text)).ToArray();
        if (!recent.Items.Cast<string>().SequenceEqual(labels))
        {
            recent.BeginUpdate();
            try { recent.Items.Clear(); recent.Items.AddRange(labels); }
            finally { recent.EndUpdate(); }
        }
        RefreshSelection();
    }

    void Choose(int index)
    {
        if (index < 0 || index >= runs.Length) return;
        follow = false;
        SelectRun(runs[index]);
    }

    void RefreshSelection()
    {
        Run selected = follow || current == null ? null : runs.FirstOrDefault(r => r.id == current.id);
        if (selected == null)
        {
            follow = true;
            selected = runs.FirstOrDefault(r => r.active) ?? runs.FirstOrDefault();
        }
        SelectRun(selected);
    }

    void SelectRun(Run next)
    {
        bool changed = current == null || next == null || current.id != next.id;
        current = next;
        bool has = next != null;
        recent.Enabled = has;
        latest.Enabled = has && !follow;
        recent.SelectedIndex = has ? Array.IndexOf(runs, next) : -1;
        empty.Visible = !has;
        viewport.Visible = has;
        stage.Text = has ? next.state : "";
        stage.ForeColor = !has ? Muted : next.failed || next.state == "待核实" ? Amber :
            next.active ? Indigo : Jade;
        meta.Text = has ? Actor(next.lead) + " 主办   ·   " + next.duration + "   ·   北京时间"
                        : "本机最近 15 轮   ·   北京时间";
        int count = has ? next.nodes.Length : 0;
        if (changed || expanded >= count) expanded = -1;
        if (!has) flow.Rows = null;
        while (cards.Count > count)
        {
            int i = cards.Count - 1;
            cards[i].Dispose();
            cards.RemoveAt(i);
        }
        while (cards.Count < count)
        {
            int i = cards.Count;
            Card card = new Card(this);
            card.TabIndex = i;
            card.Click += delegate { Expand(expanded == i ? -1 : i); };
            flow.Controls.Add(card);
            cards.Add(card);
        }
        for (int i = 0; i < count; ++i) cards[i].UpdateStep(next.nodes[i], expanded == i);
        UpdateDetail();
        LayoutFlow(changed);
    }

    void Expand(int index)
    {
        int previous = expanded;
        expanded = index;
        foreach (Card card in cards) card.Chosen = card.TabIndex == expanded;
        UpdateDetail();
        LayoutFlow(false);
        int focus = expanded < 0 ? previous : expanded;
        if (focus >= 0 && focus < cards.Count)
        {
            viewport.ScrollControlIntoView(cards[focus]);
            cards[focus].Focus();
        }
    }

    void UpdateDetail()
    {
        bool open = expanded >= 0;
        details.Visible = collapse.Visible = open;
        if (!open)
        {
            hint.Text = current == null ? "" : Hint;
            hint.ForeColor = Muted;
            details.Clear();
            return;
        }
        Step n = current.nodes[expanded];
        hint.Text = Actor(n.actor) + "  ·  " + n.title;
        hint.ForeColor = n.actor == "codex" ? Indigo : Jade;
        string content = (n.text ?? "").Replace("\r\n", "\n").Replace("\n", "\r\n");
        if (details.Text != content)
        {
            details.Text = content;
            details.Select(0, 0);
            details.ScrollToCaret();
        }
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        if (body != null) LayoutFlow(false);
    }

    void LayoutFlow(bool reset)
    {
        if (body == null || IsDisposed || Disposing || ClientSize.Width <= 0) return;
        int w = ClientSize.Width, h = ClientSize.Height;
        int pad = Px(14), right = w - pad;
        int y = Px(12), bh = Px(29);
        pick.SetBounds(right - Px(86), y, Px(86), bh);
        pin.SetBounds(pick.Left - Px(65), y, Px(62), bh);
        latest.SetBounds(pin.Left - Px(59), y, Px(49), bh);
        recent.SetBounds(pad, y + (bh - recent.Height) / 2, Math.Max(Px(90), latest.Left - Px(8) - pad), bh);
        meta.SetBounds(pad, Px(46), Math.Max(1, w - 2 * pad - Px(108)), Px(25));
        stage.SetBounds(right - Px(108), meta.Top, Px(108), meta.Height);
        int footer = expanded < 0 ? Px(36) : Math.Min(Px(258), h * 43 / 100);
        int bottom = h - footer;
        hint.SetBounds(pad, bottom + Px(3), Math.Max(1, right - pad - Px(72)), Px(27));
        collapse.SetBounds(right - Px(54), bottom + Px(2), Px(54), Px(26));
        details.SetBounds(pad, bottom + Px(35), right - pad, Math.Max(1, footer - Px(46)));
        int top = Px(74);
        viewport.SetBounds(pad, top, Math.Max(1, right - pad), Math.Max(1, bottom - top - Px(5)));
        empty.Bounds = viewport.Bounds;
        if (current == null) return;
        var rows = cards.GroupBy(b => b.Data.row).OrderBy(g => g.Key).Select(g => g.ToArray()).ToArray();
        var gaps = new int[rows.Length];
        for (int i = 1; i < rows.Length; ++i)
        {
            bool fromPair = rows[i - 1].Length == 2, toPair = rows[i].Length == 2;
            gaps[i] = Px(fromPair && toPair ? CrossLinks.SwapGap :
                         fromPair || toPair ? CrossLinks.BranchGap : 19);
        }
        int content = rows.Sum(row => Px(row.Length == 2 ? 101 : 78)) + gaps.Sum();
        int width = viewport.Width - (content <= viewport.Height ? 0 :
            Math.Max(Px(20), SystemInformation.VerticalScrollBarWidth));
        width = Math.Max(1, width);
        flow.Size = new Size(width, content);
        int dy = 0, sep = Px(12);
        for (int r = 0; r < rows.Length; ++r)
        {
            Card[] row = rows[r];
            dy += gaps[r];
            int height = Px(row.Length == 2 ? 101 : 78);
            int cell = row.Length == 2 ? (width - sep) / 2 : width;
            for (int i = 0; i < row.Length; ++i)
            {
                row[i].Narrow = row.Length == 2;
                row[i].SetBounds(i * (cell + sep), dy, cell, height);
            }
            dy += height;
        }
        flow.Rows = rows;
        flow.Invalidate();
        if (reset) viewport.AutoScrollPosition = Point.Empty;
    }

    static Color Wash(Color color, int weight)
    {
        return Color.FromArgb(255 - (255 - color.R) * weight / 100,
                              255 - (255 - color.G) * weight / 100,
                              255 - (255 - color.B) * weight / 100);
    }

    sealed class FlowCanvas : Panel
    {
        public History OwnerWindow;
        public Card[][] Rows;
        public FlowCanvas() { DoubleBuffered = true; BackColor = Color.White; }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (Rows == null || OwnerWindow == null) return;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            for (int row = 1; row < Rows.Length; ++row)
            {
                Card[] a = Rows[row - 1], b = Rows[row];
                if (a.Length == 1 && b.Length == 1)
                {
                    Link(e.Graphics, a[0], b[0]);
                    continue;
                }
                // Split according to the receiving models, then keep each
                // outgoing draft or review in its author's color.
                Card[] pair = a.Length == 2 ? a : b;
                CrossLinks.Draw(e.Graphics, OwnerWindow.unit, a[0].Bottom, b[0].Top,
                    pair[0].Left + pair[0].Width / 2f, pair[1].Left + pair[1].Width / 2f,
                    a.Length == 2, b.Length == 2,
                    a[0].Data.state == "done", a[a.Length - 1].Data.state == "done",
                    pair[0].Data.actor, pair[1].Data.actor);
            }
        }

        void Link(Graphics g, Card source, Card dest)
        {
            int x = source.Left + source.Width / 2, y = source.Bottom + 1;
            int tx = dest.Left + dest.Width / 2, ty = dest.Top - 2;
            int stem = OwnerWindow.Px(7), wing = OwnerWindow.Px(4);
            bool done = source.Data.state == "done";
            using (Pen line = new Pen(Wash(done ? Jade : Muted, done ? 60 : 33), 1.3f * OwnerWindow.unit))
            {
                if (!done) line.DashStyle = DashStyle.Dash;
                g.DrawLines(line, new[] { new Point(x, y), new Point(x, y + stem),
                    new Point(tx, ty - stem), new Point(tx, ty) });
                line.DashStyle = DashStyle.Solid;
                g.DrawLines(line, new[] { new Point(tx - wing, ty - wing), new Point(tx, ty),
                                         new Point(tx + wing, ty - wing) });
            }
        }
    }

    sealed class Card : Button
    {
        readonly History owner;
        bool hover, selected;
        public Step Data;
        public bool Narrow;
        public bool Chosen
        {
            set { if (value != selected) { selected = value; Invalidate(); } }
        }

        public Card(History history)
        {
            owner = history;
            Cursor = Cursors.Hand;
            FlatStyle = FlatStyle.Flat;
            TabStop = true;
            DoubleBuffered = true;
        }

        public void UpdateStep(Step value, bool chosen)
        {
            Data = value;
            Chosen = chosen;
            AccessibleName = Actor(value.actor) + " " + value.title + " " + StateText(value.state);
            AccessibleDescription = Summary(value.text);
            Invalidate();
        }

        string StateText(string state)
        {
            if (state == "done") return "已完成";
            if (state == "failed") return "未完成";
            if (state == "running") return "进行中";
            if (owner.current == null || owner.current.active) return "等待中";
            return owner.current.failed ? "未执行" : "待核实";
        }

        protected override void OnMouseEnter(EventArgs e)
        { base.OnMouseEnter(e); hover = true; Invalidate(); }
        protected override void OnMouseLeave(EventArgs e)
        { base.OnMouseLeave(e); hover = false; Invalidate(); }

        void Line(Graphics g, string value, Font font, Color c, int x, int y, int w, bool right)
        {
            if (w < 1) return;
            var flags = TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter |
                TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding | TextFormatFlags.EndEllipsis;
            if (right) flags |= TextFormatFlags.Right;
            TextRenderer.DrawText(g, value ?? "", font, new Rectangle(x, owner.Px(y), w, owner.Px(20)), c, flags);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Color.White);
            if (Data == null || Width < 20 || Height < 20) return;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            bool running = Data.state == "running", done = Data.state == "done", failed = Data.state == "failed";
            Color actor = Data.actor == "codex" ? Indigo : Data.actor == "agy" ? Jade : Muted;
            Color accent = failed ? Amber : done || running ? actor : Muted;
            int d = owner.Px(15), x = owner.Px(12), right = Width - x;
            int w = Width - 3, h = Height - 3;
            using (GraphicsPath box = new GraphicsPath())
            {
                box.AddArc(1, 1, d, d, 180, 90);
                box.AddArc(w - d, 1, d, d, 270, 90);
                box.AddArc(w - d, h - d, d, d, 0, 90);
                box.AddArc(1, h - d, d, d, 90, 90);
                box.CloseFigure();
                using (Brush fill = new SolidBrush(Wash(accent, selected || hover || running ? 9 : 4)))
                    g.FillPath(fill, box);
                using (Pen edge = new Pen(Wash(accent, selected || running ? 90 : 28),
                                          owner.unit * (selected || running ? 1.7f : 1.0f)))
                    g.DrawPath(edge, box);
            }
            int label = owner.Px(62), status = owner.Px(64);
            Line(g, Actor(Data.actor), owner.bold, actor, x, 7, label, false);
            Line(g, StateText(Data.state), owner.small, failed ? Amber : done ? Jade : accent,
                 right - status, 7, status, true);
            Line(g, Data.title, owner.bold, Ink, Narrow ? x : x + label, Narrow ? 29 : 7,
                 Narrow ? right - x : right - x - label - status, false);
            Line(g, Summary(Data.text), owner.body, Muted, x, Narrow ? 51 : 29, right - x, false);
            string when = String.Join("   ·   ", new[] { Data.time, Data.duration }
                .Where(t => !String.IsNullOrEmpty(t)));
            Line(g, when, owner.small, running ? accent : Muted, x, Narrow ? 73 : 51,
                 right - x - owner.Px(16), false);
            int cx = right - owner.Px(6), cy = owner.Px(Narrow ? 83 : 61), size = owner.Px(4);
            int offset = selected ? size : -size;
            using (Pen arrow = new Pen(Muted, 1.5f * owner.unit))
                g.DrawLines(arrow, new[] { new Point(cx - size, cy + offset / 2),
                    new Point(cx, cy - offset / 2), new Point(cx + size, cy + offset / 2) });
            if (Focused && ShowFocusCues)
                ControlPaint.DrawFocusRectangle(g, Rectangle.Inflate(ClientRectangle, -5, -5));
        }
    }

    // Synthetic, offline smoke check for an STA Windows runner.
    public static void Test()
    {
        using (History view = new History())
        {
            view.Render("{\"status\":\"ready\",\"runs\":[]}");
            if (view.current != null || view.Pinned) throw new InvalidOperationException("Empty history");
            var rows = new[] { 0, 1, 1, 2, 2, 3 };
            var steps = rows.Select((row, i) => new Step { row = row, actor = i == 0 ? "user" :
                i % 2 == 0 ? "agy" : "codex", title = "步骤", text = "测试 " + i, state = "done" }).ToArray();
            var one = new Run { id = "a", mode = "cross", nodes = steps, lead = "codex", state = "已完成" };
            var two = new Run { id = "b", mode = "pair", nodes = new[] { steps[0] }, lead = "agy",
                                state = "准备方案中", active = true };
            var input = new Snapshot { status = "waiting-agy", runs = new[] { one, two } };
            view.Render(view.json.Serialize(input));
            if (view.current == null || view.current.id != "b")
                throw new InvalidOperationException("Follow active run");
            view.Choose(0);
            view.Expand(2);
            one.duration = "1 分 20 秒";
            view.Render(view.json.Serialize(input));
            if (view.current.id != "a" || view.flow.Rows.Length != 4 || view.flow.Rows[1].Length != 2 ||
                view.details.Text != "测试 2") throw new InvalidOperationException("Cross-review layout");
            view.Render("{\"status\":\"ready\",\"runs\":[]}");
            if (view.cards.Count != 0 || view.expanded != -1) throw new InvalidOperationException("Reset");
        }
    }
}
