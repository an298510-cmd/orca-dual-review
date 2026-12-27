using System;

static class Modes
{
    public static readonly string[] Keys = { "normal","pair","deep","cross" };
    public static readonly string[] Names = { "普通模式","双人协作","深度会审","交叉会审" };
    public static string Name(string mode) { return Names[Array.IndexOf(Keys,mode)]; }
    public static string Prefix(string mode)
    {
        return mode == "normal" ? "" : "【" + Name(mode) +
            "，请先在 PowerShell 运行 & \"$env:LOCALAPPDATA\\OrcaDualReview\\review.exe\"】 ";
    }
    public static string Detect(string draft)
    {
        string text = (draft ?? "").Replace('\u00a0', ' ');
        foreach (string mode in Keys)
            if (mode != "normal" && text.StartsWith(Prefix(mode).TrimEnd(), StringComparison.Ordinal)) return mode;
        return "normal";
    }
    public static string Strip(string draft)
    {
        string mode = Detect(draft);
        if (mode == "normal") return draft;
        int i = Prefix(mode).Length - 1;
        if (draft.Length > i && (draft[i]==' ' || draft[i]=='\u00a0')) ++i;
        return draft.Substring(i);
    }
}
