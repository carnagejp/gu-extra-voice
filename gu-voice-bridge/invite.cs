// The game copies an invitation for the storyteller (an AI) to the clipboard. This adds which voice number fits which age,
// made from the voices in use now. Windows tells when something is copied (nothing is asked for in between); the text is read
// only when the game itself is the one that copied, it is changed only when it is the storyteller's invitation, and nothing
// of it is kept or written down.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

static partial class Relay
{
    static class Invite
    {
        const string Begin = "Please be the hidden storyteller of my Galaxy Unwritten game", Mark = "[エキストラボイス]";
        public static bool Use = true; public static string Game = "SpaceFreelancer-Win64-Shipping";

        [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
        [DllImport("user32.dll")] static extern IntPtr GetClipboardOwner();
        [DllImport("user32.dll")] static extern bool AddClipboardFormatListener(IntPtr w);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint pid);

        static Ear ear; // kept, or the window would be cleared away

        public static void Start()
        {
            if (!Use) return;
            var t = new Thread(delegate() { try { ear = new Ear(); Application.Run(); } catch (Exception e) { Note("invitation: " + e.GetType().Name); } });
            t.IsBackground = true; t.SetApartmentState(ApartmentState.STA); t.Start();
        }

        // A window that is never shown: Windows sends it a message when the clipboard has changed.
        class Ear : NativeWindow
        {
            public Ear()
            {
                CreateHandle(new CreateParams { Parent = new IntPtr(-3) }); // HWND_MESSAGE
                if (!AddClipboardFormatListener(Handle)) Note("invitation: no listener");
            }
            protected override void WndProc(ref Message m)
            {
                if (m.Msg == 0x031D) Changed(); // WM_CLIPBOARDUPDATE
                base.WndProc(ref m);
            }
        }

        static void Changed()
        {
            try
            {
                uint now = GetClipboardSequenceNumber();
                if (!OfGame(GetClipboardOwner()) || !Switch.On() || !Clipboard.ContainsText()) return;
                string t = Clipboard.GetText();
                if (!t.StartsWith(Begin, StringComparison.Ordinal) || t.Contains(Mark)) return;
                string add = Voices(); if (add == "") return;
                if (GetClipboardSequenceNumber() != now) return; // something newer is there, with a message of its own
                string all = t.TrimEnd() + "\n\n" + add;
                Clipboard.SetDataObject(t.Contains("\r\n") ? all.Replace("\r\n", "\n").Replace("\n", "\r\n") : all, true, 5, 50);
                Note("invitation: voices added");
            }
            catch (Exception e) { Note("invitation: " + e.GetType().Name); } // the invitation stays as the game made it
        }

        static bool OfGame(IntPtr w)
        {
            uint pid; if (w == IntPtr.Zero || GetWindowThreadProcessId(w, out pid) == 0) return false;
            try { using (Process p = Process.GetProcessById((int)pid)) return string.Equals(p.ProcessName, Game, StringComparison.OrdinalIgnoreCase); } catch { return false; }
        }

        // The numbers the storyteller may give, and the game's voices behind them.
        static readonly string[] numbers = { "M1", "F2", "M2", "F4", "M4", "F1", "M3", "F3", "M5", "F5", "M3+M4", "F1+F3" };
        static readonly string[] ages = { "20", "25", "30", "50", "70" }, spans = { "22歳まで", "23〜29歳", "30〜44歳", "45〜62歳", "63歳から" };

        public static string Voices()
        {
            var fits = new Dictionary<string, List<int>>();
            for (int n = 0; n < numbers.Length; n++)
            {
                string[] v = numbers[n].Split('+');
                string[] row = Vox.Row(new[] { "say", "0", "ja", v[0], v.Length > 1 ? v[1] : "-", v.Length > 1 ? "0.50" : "0.00", "1.10" }, "人物", true);
                string who = row == null ? "" : Kind(row[1]); if (who == "") continue;
                // The storyteller gives the person's sex, and the game takes the number as it is: only voices of the same sex are told.
                if (who[0] != numbers[n][0]) continue;
                List<int> l; if (!fits.TryGetValue(who, out l)) fits[who] = l = new List<int>();
                l.Add(n);
            }
            if (fits.Count == 0) return "";
            var o = new StringBuilder(Mark + " 人物の声を年齢に合わせるためのお願い\n");
            o.Append("- 人物を作るとき（act の person と plan の cast）は、female と age に加えて、voice も必ず下の番号（数字）で付けてください。省くと、年齢に関係なく声が選ばれます。\n");
            o.Append("- 番号が2つ以上あるときは、まだ使っていないものを選んでください。1つなら、ほかの人物と重なってもかまいません。表にない年代は、近い年代の番号を使ってください。\n");
            o.Append("- 登場済みの人物の声は、私が頼んだとき以外は変えないでください。番号をセリフや文章に出さないでください。\n");
            foreach (string sex in new[] { "F", "M" })
            {
                var parts = new List<string>();
                for (int i = 0; i < ages.Length; i++) { List<int> l; if (fits.TryGetValue(sex + ages[i], out l)) parts.Add(spans[i] + " " + string.Join("か", l)); }
                if (parts.Count > 0) o.Append((sex == "F" ? "女性（female: true）: " : "男性（female: false）: ") + string.Join(" / ", parts) + "\n");
            }
            return o.ToString();
        }

        // "F30B", "女性3B", "103" -> "F30"; "" for a speaker whose age is not known (one of the player's own).
        static string Kind(string who)
        {
            string w = who.Trim().Normalize(NormalizationForm.FormKC).Replace(" ", ""); int n;
            if (int.TryParse(w, out n)) { int k = n % 100; return n > 0 && n < 300 && k >= 1 && k <= 10 ? (k <= 5 ? "F" : "M") + ages[(k - 1) % 5] : ""; }
            Match a = Regex.Match(w, "^([FM])(20|25|30|50|70)[ABC]?(?![0-9A-Z])", RegexOptions.IgnoreCase); if (a.Success) return a.Groups[1].Value.ToUpperInvariant() + a.Groups[2].Value;
            Match b = Regex.Match(w, "^([女男])性([1-5])[BC]?(?![0-9A-Z])", RegexOptions.IgnoreCase); if (b.Success) return (b.Groups[1].Value == "女" ? "F" : "M") + ages[int.Parse(b.Groups[2].Value) - 1];
            return "";
        }
    }
}
