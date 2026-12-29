// Started by Steam in front of the game (launch options: "...\\gu_start.exe" %command%). A game update puts the game's own
// gu_voice.exe back; this puts the relay in again and then starts the game. Whatever goes wrong here, the game starts.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;

[assembly: AssemblyTitle("gu_start")]
[assembly: AssemblyVersion("0.7.3.0")]

static class Start
{
    static string here = AppDomain.CurrentDomain.BaseDirectory;

    static int Main()
    {
        try { Fix(); } catch (Exception e) { Note("失敗: " + e.Message); }
        string exe, rest; Cut(Environment.CommandLine, out exe, out rest); // this program
        Cut(rest, out exe, out rest);                                      // the game
        if (exe == "") return 0;
        try
        {
            var si = new ProcessStartInfo(exe, rest); si.UseShellExecute = false;
            using (Process p = Process.Start(si)) { p.WaitForExit(); return p.ExitCode; } // Steam sees the game as running
        }
        catch (Exception e) { Note("ゲームを起動できません: " + e.Message); return 1; }
    }

    static void Cut(string line, out string first, out string rest)
    {
        line = line.TrimStart(); int i;
        if (line.StartsWith("\"", StringComparison.Ordinal)) { i = line.IndexOf('"', 1); if (i < 0) i = line.Length; first = line.Substring(1, i - 1); i = Math.Min(line.Length, i + 1); }
        else { i = line.IndexOf(' '); if (i < 0) i = line.Length; first = line.Substring(0, i); }
        rest = line.Substring(i).TrimStart();
    }

    static void Fix()
    {
        string v = "";
        foreach (string x in File.ReadAllLines(Path.Combine(here, "bridge_settings.txt"), Encoding.UTF8)) if (x.StartsWith("game=", StringComparison.Ordinal)) v = x.Substring(5).Trim();
        string exe = Path.Combine(v, "gu_voice.exe"), engine = Path.Combine(v, "gu_voice_engine.exe"), relay = Path.Combine(here, "build\\gu_voice.exe");
        if (v == "" || !File.Exists(Path.Combine(v, "gu_voice_bridge.cfg"))) return; // switched back on purpose
        if (!File.Exists(exe) || !File.Exists(relay)) { Note("ファイルが足りないため、付け直しませんでした。"); return; }
        if (Title(exe).StartsWith("gu_voice relay", StringComparison.Ordinal)) return; // still in, or another relay of the player's
        if (!Title(relay).StartsWith("gu_voice relay (VOICEVOX", StringComparison.Ordinal)) return;
        Put(exe, engine); Put(relay, exe); // the new engine is kept first: at no moment is it lost
        Note("ゲームの更新で外れていた中継を付け直しました。");
    }

    static string Title(string at) { return FileVersionInfo.GetVersionInfo(at).FileDescription ?? ""; }

    static void Put(string a, string b)
    {
        string t = b + ".new"; File.Copy(a, t, true);
        if (File.Exists(b)) File.Replace(t, b, null); else File.Move(t, b);
    }

    static void Note(string t)
    {
        try { Directory.CreateDirectory(Path.Combine(here, "log")); File.AppendAllText(Path.Combine(here, "log\\start.txt"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\t" + t + "\r\n", Encoding.UTF8); } catch { }
    }
}
