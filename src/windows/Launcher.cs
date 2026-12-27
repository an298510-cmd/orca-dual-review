using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;

// Console entry point used by the visible PowerShell marker. No shell, no
// round-tripping of the question or evidence through command line arguments.
class Launcher {
    static int Main(string[] args) {
        try {
            bool test = args.Length == 1 && args[0]=="--test";
            if (!test && args.Length!=0 && !(args.Length==2 && args[0]=="核对" &&
                Regex.IsMatch(args[1], @"\A[0-9a-f]{24}\z"))) return 2;
            string script = Path.Combine(Paths.Source,"review.py");
            string cmd = test ? "-IB -X utf8 -c \"import sqlite3,msvcrt\"" :
                "-IB -X utf8 \""+script+"\""+(args.Length==2 ? " 核对 "+args[1] : "");
            var start = new ProcessStartInfo(Paths.Python,cmd) {
                UseShellExecute=false, WorkingDirectory=Paths.Source
            };
            using(var proc=Process.Start(start)) {
                proc.WaitForExit();
                return proc.ExitCode;
            }
        } catch {
            Console.Error.WriteLine("双审启动失败，请检查 Python 与插件版本。");
            return 1;
        }
    }
}
