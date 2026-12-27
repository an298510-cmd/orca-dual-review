// Framework 4.8 / C# 5. No global input, focus changes or clipboard access.
// Use a background MTA thread for UI Automation. A stale element is a miss.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

public sealed class Anchor
{
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetClassName(IntPtr hwnd, StringBuilder value, int length);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);

    public Rectangle Frame { get; private set; }
    public string Lead { get; private set; }
    public string Mode { get; private set; }

    IntPtr window;
    uint pid;
    int[] editorId, modelId;
    string modelLabel;
    // Do not retain a COM element across threads or use the previous editor
    // to make edits. Reacquire on each click and compare against this snapshot.
    string draft;

    Anchor() { }

    static bool Foreground(out IntPtr hwnd, out uint owner)
    {
        hwnd = GetForegroundWindow();
        owner = 0;
        if (hwnd == IntPtr.Zero || GetWindowThreadProcessId(hwnd, out owner) == 0) return false;
        var name = new StringBuilder(128);
        if (GetClassName(hwnd, name, name.Capacity) == 0 ||
            !name.ToString().StartsWith("Chrome_WidgetWin_", StringComparison.Ordinal)) return false;
        using (Process p = Process.GetProcessById((int)owner))
            return String.Equals(p.ProcessName, "Orca", StringComparison.OrdinalIgnoreCase);
    }

    public static bool IsOrcaForeground()
    {
        try { IntPtr hwnd; uint id; return Foreground(out hwnd, out id); }
        catch (Exception) { return false; }
    }

    public bool SameTarget(Anchor other)
    {
        return other != null && window == other.window && pid == other.pid &&
            Lead == other.Lead && modelLabel == other.modelLabel &&
            editorId.SequenceEqual(other.editorId) && modelId.SequenceEqual(other.modelId);
    }

    static Rectangle Bounds(System.Windows.Rect r)
    {
        if (r.IsEmpty || r.Width <= 0 || r.Height <= 0) return Rectangle.Empty;
        return Rectangle.FromLTRB((int)Math.Floor(r.Left), (int)Math.Floor(r.Top),
                                  (int)Math.Ceiling(r.Right), (int)Math.Ceiling(r.Bottom));
    }

    internal static string Provider(string label)
    {
        if (String.IsNullOrWhiteSpace(label)) return null;
        string name = label.Replace('，', ',').Split(',').Last().Trim().ToLowerInvariant();
        if (name == "codex") return "codex";
        if (name == "antigravity" || name == "反重力") return "agy";
        return null;
    }

    internal static bool Attachment(string label)
    {
        switch ((label ?? "").Trim().ToLowerInvariant()) {
            case "attach file": case "attach files": case "附加文件": case "添加附件":
            case "附加檔案": case "新增附件": return true;
            default: return false;
        }
    }

    static int Px(double scale, int dips) { return (int)Math.Ceiling(scale * dips); }
    static int Mid(Rectangle r) { return r.Top + r.Height / 2; }

    // Work in physical UIA coordinates, including negative virtual desktops.
    // Only use the toolbar gap between Attach and the model selector.
    internal static Rectangle Placement(Rectangle area, Rectangle attach, Rectangle model,
                                        IEnumerable<Rectangle> obstacles, double scale)
    {
        if (scale < 0.75 || scale > 6 || attach.IsEmpty || model.IsEmpty ||
            !area.Contains(attach) || !area.Contains(model) ||
            Math.Abs(Mid(attach) - Mid(model)) > Px(scale, 7)) return Rectangle.Empty;
        int h = Px(scale, 28), y = Mid(attach) - h / 2;
        int left = attach.Right, right = model.Left, pad = Px(scale, 4);
        if (right - left < Px(scale, 42) + 2 * pad || y < area.Top || y + h > area.Bottom)
            return Rectangle.Empty;
        int best = 0, x = left;
        foreach (Rectangle b in obstacles.OrderBy(a => a.Left)) {
            if (b.Bottom <= y || b.Top >= y + h || b.Right <= left) continue;
            if (b.Left >= right) break;
            if (b.Left - left > best) { best = b.Left - left; x = left; }
            left = Math.Max(left, b.Right);
        }
        if (right - left > best) { best = right - left; x = left; }
        foreach (int dips in new int[] { 90, 70, 42 }) {
            int w = Px(scale, dips);
            if (w + 2 * pad <= best) return new Rectangle(x + pad, y, w, h);
        }
        return Rectangle.Empty;
    }

    static bool Expanded(AutomationElement e)
    {
        object value;
        if (!e.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out value)) return false;
        ExpandCollapseState state = ((ExpandCollapsePattern)value).Current.ExpandCollapseState;
        return state == ExpandCollapseState.Expanded || state == ExpandCollapseState.PartiallyExpanded;
    }

    static readonly Condition Controls = new OrCondition(
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button),
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.SplitButton),
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ComboBox),
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem),
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Hyperlink),
        new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.CheckBox));

    bool Locate(AutomationElement group, Rectangle area, Rectangle edit, double scale)
    {
        var cache = new CacheRequest();
        cache.Add(AutomationElement.BoundingRectangleProperty);
        cache.Add(AutomationElement.NameProperty);
        cache.Add(AutomationElement.ControlTypeProperty);
        cache.Add(AutomationElement.IsOffscreenProperty);
        AutomationElementCollection controls;
        using (cache.Activate()) controls = group.FindAll(TreeScope.Descendants, Controls);
        if (controls.Count > 60) return false;
        var obstacles = new List<Rectangle>();
        Rectangle attach = Rectangle.Empty, model = Rectangle.Empty;
        AutomationElement picker = null;
        foreach (AutomationElement control in controls) {
            var c = control.Cached;
            Rectangle b = Bounds(c.BoundingRectangle);
            if (c.IsOffscreen || b.IsEmpty || b.Right <= edit.Left || b.Left >= edit.Right ||
                b.Bottom <= edit.Bottom || b.Top > edit.Bottom + Px(scale, 80)) continue;
            obstacles.Add(b);
            if (c.ControlType != ControlType.Button && c.ControlType != ControlType.SplitButton &&
                c.ControlType != ControlType.ComboBox) continue;
            if (Expanded(control)) return false;
            if (Attachment(c.Name)) {
                if (!attach.IsEmpty) return false;
                attach = b;
            }
            if (Provider(c.Name) != null) {
                if (picker != null) return false;
                model = b;
                picker = control;
            }
        }
        if (picker == null || attach.IsEmpty || attach.Left > edit.Left + Px(scale, 80)) return false;
        Frame = Placement(area, attach, model, obstacles, scale);
        if (Frame.IsEmpty || Frame.IntersectsWith(edit)) return false;
        modelId = picker.GetRuntimeId();
        modelLabel = picker.Cached.Name;
        Lead = Provider(modelLabel);
        return modelId != null && modelId.Length > 0;
    }

    static ValuePattern Writable(AutomationElement editor)
    {
        object raw;
        if (!editor.TryGetCurrentPattern(ValuePattern.Pattern, out raw)) return null;
        var pattern = (ValuePattern)raw;
        return pattern.Current.IsReadOnly ? null : pattern;
    }

    static Anchor Snapshot(out AutomationElement editor)
    {
        editor = null;
        var a = new Anchor();
        if (!Foreground(out a.window, out a.pid)) return null;
        editor = AutomationElement.FocusedElement;
        if (editor == null) return null;
        var e = editor.Current;
        if (e.ProcessId != (int)a.pid || !e.HasKeyboardFocus || e.IsPassword || e.IsOffscreen ||
            !e.IsEnabled || (e.ControlType != ControlType.Edit && e.ControlType != ControlType.ComboBox) ||
            Expanded(editor)) return null;
        // Chromium UIA doesn't always expose DOM classes. In both cases require
        // the two independently named toolbar controls inside the SAME composer.
        string css = e.ClassName ?? "";
        if (css.Contains("ProseMirror") && !css.Contains("text-chat-foreground-strong")) return null;
        double scale = Math.Max(96u, GetDpiForWindow(a.window)) / 96.0;
        Rectangle edit = Bounds(e.BoundingRectangle);
        if (edit.Width < Px(scale, 175) || edit.Height < Px(scale, 15)) return null;

        // Ascend the focused branch only. Never search an entire session, a
        // sibling split pane, an application window or AutomationElement.Root.
        var walker = TreeWalker.RawViewWalker;
        AutomationElement parent = editor;
        bool found = false;
        for (int depth = 0; depth < 28; depth++) {
            parent = walker.GetParent(parent);
            if (parent == null) return null;
            var p = parent.Current;
            if (p.ProcessId != (int)a.pid) return null;
            if (p.NativeWindowHandle != 0 && new IntPtr(p.NativeWindowHandle) == a.window) {
                if (!found || !Bounds(p.BoundingRectangle).Contains(a.Frame)) return null;
                a.editorId = editor.GetRuntimeId();
                if (a.editorId == null || a.editorId.Length == 0) return null;
                ValuePattern value = Writable(editor);
                a.draft = value == null ? null : value.Current.Value;
                a.Mode = a.draft == null ? "normal" : Modes.Detect(a.draft);
                return GetForegroundWindow() == a.window && editor.Current.HasKeyboardFocus ? a : null;
            }
            if (found) continue;
            if (p.ControlType == ControlType.Document || p.ControlType == ControlType.Window)
                return null;
            Rectangle area = Bounds(p.BoundingRectangle);
            if (!area.Contains(edit) || area.Bottom - edit.Bottom < Px(scale, 20) ||
                area.Bottom - edit.Bottom > Px(scale, 150) || area.Width - edit.Width > Px(scale, 90))
                continue;
            found = a.Locate(parent, area, edit, scale);
        }
        return null;
    }

    public static Anchor Find()
    {
        try { AutomationElement editor; return Snapshot(out editor); }
        catch (Exception) { return null; }  // Element gone, access denied or UIA unavailable.
    }

    // ValuePattern replaces the whole field. Only do this for a verified plain
    // single line. Unknown, embedded, multiline and command drafts use manual mode.
    internal static bool Plain(string value)
    {
        if (value == null || value.Length > 12000 ||
            value.IndexOfAny(new char[] { '\r', '\n', '\t', '\uFFFC', '\u200B', '\u2028', '\u2029' }) >= 0)
            return false;
        string text = Modes.Strip(value);
        return !text.TrimStart().StartsWith("/", StringComparison.Ordinal) &&
               !text.Contains("【双人协作，") && !text.Contains("【深度会审，") &&
               !text.Contains("【交叉会审，") && !text.Contains("[Image #");
    }

    static bool Matches(string actual, string expected)
    {
        return actual != null && actual.Replace('\u00a0', ' ') == expected.Replace('\u00a0', ' ');
    }

    // Chromium may represent the paragraph break of an empty editor as a
    // newline in TextPattern only. Never trim actual user content.
    internal static bool VerifiedText(string text, string value)
    {
        return Matches(text, value) || (value == "" && (text == "\r" || text == "\n" || text == "\r\n"));
    }

    public bool Apply(string mode)
    {
        if (mode != "normal" && mode != "pair" && mode != "deep" && mode != "cross") return false;
        try {
            AutomationElement editor;
            Anchor fresh = Snapshot(out editor);
            if (!SameTarget(fresh) || draft != fresh.draft || Mode != fresh.Mode || draft == null)
                return false;
            if (mode == Mode) return true;
            if (!Plain(draft)) return false;
            object raw;
            if (!editor.TryGetCurrentPattern(TextPattern.Pattern, out raw)) return false;
            var range = ((TextPattern)raw).DocumentRange;
            if (!VerifiedText(range.GetText(-1), draft)) return false;
            foreach (AutomationElement part in range.GetChildren()) {
                if (part.Current.ControlType != ControlType.Text || part.Current.IsKeyboardFocusable)
                    return false;
            }
            string body = Modes.Strip(draft);
            string next = Modes.Prefix(mode) + body;
            ValuePattern pattern = Writable(editor);
            if (pattern == null || Expanded(editor) || !editor.Current.HasKeyboardFocus ||
                pattern.Current.Value != draft || GetForegroundWindow() != window) return false;
            // Never send keys, submit, or retry a write on a different element.
            pattern.SetValue(next);
            for (int i = 0; i < 10; i++) {
                Thread.Sleep(20);
                if (GetForegroundWindow() != window || !editor.Current.HasKeyboardFocus) return false;
                string actual = pattern.Current.Value;
                if (Matches(actual, next) || (body.Length == 0 && Matches(actual, next.TrimEnd())))
                    return true;
            }
        } catch (Exception) { return false; }
        return false;
    }
}
