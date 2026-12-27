// Offline geometry and draft tests. No application window or UIA session required.
using System;
using System.Drawing;

public static class AnchorTests
{
    static void Check(bool ok, string why)
    {
        if (!ok) throw new InvalidOperationException("Anchor: " + why);
    }

    public static void Run()
    {
        Check(Anchor.Provider("GPT-6.3, Codex") == "codex", "Codex label");
        Check(Anchor.Provider("Gemini Neon，反重力") == "agy", "localized label");
        Check(Anchor.Provider("Antigravity") == "agy", "standalone label");
        Check(Anchor.Provider("Codex CLI") == null && Anchor.Provider("Gemini") == null &&
              Anchor.Provider("Gemini, Claude") == null, "unrecognized provider");
        Check(Anchor.Attachment("Attach file") && Anchor.Attachment("附加文件") &&
              !Anchor.Attachment("Send"), "attachment button");
        foreach (string mode in new string[] { "normal", "pair", "deep", "cross" }) {
            string prefix = Modes.Prefix(mode);
            Check(Anchor.Plain(prefix + "用户草稿 🐳"), "plain " + mode);
            Check(!Anchor.Plain(prefix + "  /command"), "slash command " + mode);
            Check(!Anchor.Plain(prefix + "a\nb"), "multiline " + mode);
            Check(!Anchor.Plain(prefix + "\ufffc"), "embedded object " + mode);
            Check(!Anchor.Plain(prefix + "[Image #1]"), "attachment " + mode);
            Check(!Anchor.Plain(prefix + "a" + Modes.Prefix("cross")), "nested prefix " + mode);
        }
        Check(!Anchor.Plain(null) && Anchor.Plain(""), "unknown vs empty");
        Check(Anchor.VerifiedText("\r\n", "") && Anchor.VerifiedText("a\u00a0b", "a b"), "UIA normalization");
        Check(!Anchor.VerifiedText("a\n", "a") && !Anchor.VerifiedText("草稿", ""), "draft mismatch");
        foreach (int dpi in new int[] { 96, 120, 144, 192, 288 }) {
            double scale = dpi / 96.0;
            int px = dpi / 24;
            // Negative coordinates exercise an auxiliary monitor above and to the left.
            var area = new Rectangle(-200 * px, -40 * px, 112 * px, 36 * px);
            var attach = new Rectangle(area.Left + px, area.Bottom - 10 * px, 8 * px, 8 * px);
            var model = new Rectangle(area.Right - 36 * px, attach.Top, 28 * px, 8 * px);
            Check(!Anchor.Placement(area, attach, model, new Rectangle[0], scale).IsEmpty, "wide");
            var full = Rectangle.FromLTRB(attach.Right, attach.Top, model.Left, attach.Bottom);
            Check(Anchor.Placement(area, attach, model, new[] { full }, scale).IsEmpty, "full");
            Check(Anchor.Placement(area, model, attach, new Rectangle[0], scale).IsEmpty, "reversed");
            var otherRow = new Rectangle(model.Left, model.Top - 10 * px, model.Width, model.Height);
            Check(Anchor.Placement(area, attach, otherRow, new Rectangle[0], scale).IsEmpty, "other row");
            for (int x = attach.Left; x <= model.Left; x += px) {
                var tool = new Rectangle(x, attach.Top, 17 * px, 8 * px);
                var overlapsTool = new Rectangle(x - 3 * px, attach.Top, 8 * px, 8 * px);
                var controls = new[] { model, overlapsTool, tool, attach };
                var rect = Anchor.Placement(area, attach, model, controls, scale);
                Check(!rect.IsEmpty && area.Contains(rect), "placement within composer");
                foreach (var control in controls)
                    Check(!rect.IntersectsWith(control), "obstructing another control");
            }
        }
    }
}
