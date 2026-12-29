// 0.3: the same as 0.2, but the voices come from voice_engine (same HTTP API, port 50031). The title stays, because
// the switch scripts of 0.2 and 0.3 both know the relay by it.
// PROTOTYPE made from gu_voice_log/relay.cs (1.3.0): Japanese lines are spoken by VOICEVOX instead of the game's engine.
// The reading dictionary and the cutting into sentences are the same. Lines are done strictly one after the other.
// When VOICEVOX is not there, or fails before the first sound, the game's own engine speaks the line as before.
//
// gu_voice.exe relay: passes everything between the game and the real engine (gu_voice_engine.exe) unchanged,
// and writes down each line that is spoken. Japanese lines first go through a reading dictionary (gu_voice_dict.tsv).
// They are then handed over sentence by sentence (the model skips sounds in a long piece) and come back as the pieces of
// one line, the way the engine itself answers a long text.
// Neither may ever disturb the voice: on any error there the line goes on as the game sent it.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Net;
using System.Text.RegularExpressions;

[assembly: AssemblyTitle("gu_voice relay (VOICEVOX prototype)")]
[assembly: AssemblyVersion("0.7.3.0")]

static partial class Relay
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr a, string n);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr j, int c, IntPtr p, uint n);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);

    static string voices; static Stream toEngine; static readonly object inGate = new object(), outGate = new object();
    static volatile bool raw; // the engine speaks a form that is not known: nothing is replaced
    static readonly System.Collections.Concurrent.BlockingCollection<byte[]> lines = new System.Collections.Concurrent.BlockingCollection<byte[]>();
    static bool split = true; static string dir, dict, mydict; static bool saveWav = true; static int keepWav = 500;
    static readonly object gate = new object();
    static readonly Dictionary<uint, string> wavs = new Dictionary<uint, string>();
    static readonly System.Collections.Concurrent.BlockingCollection<Action> jobs = new System.Collections.Concurrent.BlockingCollection<Action>();

    static void Log(Action a) { try { jobs.Add(a); } catch { } }

    static int Main()
    {
        string here = AppDomain.CurrentDomain.BaseDirectory;
        dir = Path.Combine(here, "bridge_log"); voices = Path.Combine(here, "voices.tsv");
        try
        {
            foreach (string raw in File.ReadAllLines(Path.Combine(here, "gu_voice_bridge.cfg"), Encoding.UTF8))
            {
                int i = raw.IndexOf('='); if (i < 0) continue;
                string k = raw.Substring(0, i).Trim(), v = raw.Substring(i + 1).Trim();
                if (k == "dir" && v != "") dir = v;
                if (k == "dict") dict = v;
                if (k == "mydict") mydict = v;
                if (k == "voices") voices = v;
                if (k == "myvoices") Vox.Mine = v;
                if (k == "lines") Roles.List = v;
                if (k == "profile") Switch.Profile = v;
                if (k == "invite") Invite.Use = v != "0";
                if (k == "url") Vox.Url = v.TrimEnd('/');
                if (k == "engine") Vox.Exe = v;
                if (k == "split") split = v != "0";
                if (k == "wav") saveWav = v != "0";
                if (k == "keep") int.TryParse(v, out keepWav);
            }
        }
        catch { }

        var worker = new Thread(delegate() { foreach (Action a in jobs.GetConsumingEnumerable()) { try { a(); } catch { } } });
        worker.IsBackground = true; worker.Start();

        var si = new ProcessStartInfo(Path.Combine(here, "gu_voice_engine.exe"), TailOfCommandLine());
        si.UseShellExecute = false; si.CreateNoWindow = true;
        si.RedirectStandardInput = si.RedirectStandardOutput = si.RedirectStandardError = true;
        Process p;
        try { p = Process.Start(si); }
        catch (Exception e)
        {
            byte[] m = Encoding.UTF8.GetBytes("gu_voice relay: " + e.Message + "\n");
            try { Console.OpenStandardError().Write(m, 0, m.Length); } catch { }
            return 1;
        }
        TieToThis(p);

        toEngine = p.StandardInput.BaseStream;
        Note("start 0.7.3 pid " + Process.GetCurrentProcess().Id + " " + Environment.CommandLine);
        Vox.Start(voices); Invite.Start();
        var speaker = new Thread(delegate() { foreach (byte[] x in lines.GetConsumingEnumerable()) { try { Speak(x); } catch (Exception e) { Note("line: " + e); } } });
        speaker.IsBackground = true; speaker.Start();

        var tin = new Thread(delegate()
        {
            var line = new MemoryStream(); var buf = new byte[65536];
            try
            {
                Stream s = Console.OpenStandardInput(); int n;
                while ((n = s.Read(buf, 0, buf.Length)) > 0)
                {
                    for (int i = 0; i < n; i++)
                    {
                        line.WriteByte(buf[i]);
                        if (buf[i] != 10) continue;
                        byte[] given = line.ToArray(); line.SetLength(0);
                        if (given.Length > 4 && given[0] == 's' && given[1] == 'a' && given[2] == 'y' && given[3] == 9) { lines.Add(given); continue; }
                        ToEngine(given); // anything but a line to speak goes on at once
                        string other = Text(given); DateTime now = DateTime.Now;
                        Log(delegate { Directory.CreateDirectory(dir); File.AppendAllText(Path.Combine(dir, "commands.txt"), now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "\t" + other + "\r\n", Encoding.UTF8); });
                    }
                }
                if (line.Length > 0) ToEngine(line.ToArray());
            }
            catch { }
            try { toEngine.Close(); } catch { }
        });
        tin.IsBackground = true; tin.Start();

        var terr = new Thread(delegate() { Copy(p.StandardError.BaseStream, Console.OpenStandardError()); });
        terr.IsBackground = true; terr.Start();
        var tout = new Thread(delegate() { Answers(p.StandardOutput.BaseStream, Out); });
        tout.IsBackground = true; tout.Start();

        p.WaitForExit(); tout.Join(3000); terr.Join(1000);
        jobs.CompleteAdding(); worker.Join(3000);
        return p.ExitCode;
    }

    static void Copy(Stream a, Stream b)
    {
        var buf = new byte[65536]; int n;
        try
        {
            while ((n = a.Read(buf, 0, buf.Length)) > 0)
            {
                b.Write(buf, 0, n); b.Flush();
            }
        }
        catch { }
    }

    static string TailOfCommandLine()
    {
        string c = Environment.CommandLine; int i = 0;
        if (c.StartsWith("\"")) { i = c.IndexOf('"', 1) + 1; } else { while (i < c.Length && c[i] != ' ') i++; }
        return c.Substring(i).TrimStart();
    }

    // The engine ends with this program, however the game ends it.
    static void TieToThis(Process p)
    {
        try
        {
            IntPtr job = CreateJobObject(IntPtr.Zero, null);
            int size = IntPtr.Size == 8 ? 144 : 112;
            IntPtr info = Marshal.AllocHGlobal(size);
            for (int i = 0; i < size; i++) Marshal.WriteByte(info, i, 0);
            Marshal.WriteInt32(info, 16, 0x2000); // KILL_ON_JOB_CLOSE
            SetInformationJobObject(job, 9, info, (uint)size);
            AssignProcessToJobObject(job, p.Handle);
        }
        catch { }
    }

    // say <id> <language> <voice> <voice 2> <mix> <speed> <semitones> <steps> <seed> <text>
    static string Text(byte[] b) { return Encoding.UTF8.GetString(b).TrimEnd('\r', '\n'); }
    static void Note(string t) { string at = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff"); Log(delegate { Directory.CreateDirectory(dir); File.AppendAllText(Path.Combine(dir, "events.txt"), at + "\t" + t + "\r\n", Encoding.UTF8); }); }
    static void ToEngine(byte[] b) { lock (inGate) { toEngine.Write(b, 0, b.Length); toEngine.Flush(); } }

    // One line from the game, start to end. The next one waits.
    class Turn { public uint Id; public ManualResetEvent Done = new ManualResetEvent(false); public Stopwatch Clock = Stopwatch.StartNew(); public long First = -1; }
    static volatile Turn turn;
    static void Speak(byte[] given)
    {
        DateTime now = DateTime.Now; string t = Text(given); string[] f = t.Split(new[] { '\t' }, 11);
        uint id; if (f.Length < 11 || !uint.TryParse(f[1], out id)) { ToEngine(given); return; }
        byte[] said = Reading.Apply(given, dict, mydict); string read = Text(said).Split(new[] { '\t' }, 11)[10];
        string wav = "";
        if (saveWav) { wav = now.ToString("yyyyMMdd_HHmmss_fff") + "_" + id + ".wav"; string at = Path.Combine(dir, "wav", wav); Log(delegate { wavs[id] = at; }); }
        var mine = new Turn { Id = id }; turn = mine;
        string by = null, part = Roles.Of(f); int parts = 0;
        bool on = Switch.On();
        if (f[2] == "ja" && !raw && on)
        {
            List<string> cut = split ? Pieces.Cut(read) : new List<string> { read };
            parts = cut.Count; try { by = Vox.Speak(id, f, part, cut); } catch (Exception e) { Note("voice_engine: " + e); }
        }
        if (by == null)
        {
            by = on ? "付属" : "付属（OFF）";
            List<byte[]> pieces = Pieces.Of(said, split); parts = pieces.Count;
            foreach (byte[] x in pieces) ToEngine(x);
            if (!raw) mine.Done.WaitOne(60000);
        }
        long first = mine.First, all = mine.Clock.ElapsedMilliseconds;
        Log(delegate
        {
            Directory.CreateDirectory(dir);
            string file = Path.Combine(dir, now.ToString("yyyy-MM-dd") + ".tsv"); bool fresh = !File.Exists(file);
            using (var s = new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.ReadWrite))
            using (var w = new StreamWriter(s, new UTF8Encoding(fresh)))
            {
                if (fresh) w.WriteLine("時刻\t言語\t声1\t声2\t混合\t速度\t半音\tWAV\tセリフ\t読み（置換したとき）\t分割\t読み手\t最初の音まで(ms)\t全部(ms)\t役");
                w.WriteLine(string.Join("\t", new[] { now.ToString("HH:mm:ss"), f[2], f[3], f[4], f[5], f[6], f[7], wav, f[10], read == f[10] ? "" : read, parts.ToString(), by, first.ToString(), all.ToString(), part }));
            }
        });
    }

    // Everything the game hears goes through here, one whole answer at a time.
    static void Emit(byte[] f, int len, uint id, uint rate, int st)
    {
        lock (outGate) { Stream o = Out; o.Write(f, 0, len); o.Flush(); }
        Turn t = turn; if (t != null && t.Id == id && t.First < 0) t.First = t.Clock.ElapsedMilliseconds;
        if (saveWav && st <= 1) Log(delegate
        {
            MemoryStream q; if (!pcm.TryGetValue(id, out q)) pcm[id] = q = new MemoryStream();
            q.Write(f, 20, len - 20);
            if (st == 1) { pcm.Remove(id); Save(id, rate, q.ToArray()); }
        });
        if (st != 0 && t != null && t.Id == id) t.Done.Set();
    }
    static readonly Stream Out = Console.OpenStandardOutput();
    static readonly Dictionary<uint, MemoryStream> pcm = new Dictionary<uint, MemoryStream>();

    // voices.tsv: "voice of the game<TAB>speaker (or style id)<TAB>speed<TAB>pitch", read again whenever it changes.
    // The player's own table (Mine) has the same form and wins row by row.
    static class Vox
    {
        public static string Url = "http://127.0.0.1:50031";
        public static string Exe = ""; static readonly object wakeGate = new object(); static DateTime woken;
        public static string Mine = ""; static volatile bool up; static string file, stamp = "";
        static Dictionary<string, string[]> map = new Dictionary<string, string[]>(), mine = new Dictionary<string, string[]>();
        static volatile List<string[]> styles; // speaker, style, id

        public static void Start(string voices)
        {
            file = voices; if (Switch.On()) Wake();
            var t = new Thread(delegate()
            {
                while (true)
                {
                    try
                    {
                        Get("/version", 1500);
                        if (styles == null) styles = Styles(Encoding.UTF8.GetString(Get("/speakers", 5000)));
                        up = true;
                    }
                    catch { up = false; styles = null; }
                    Thread.Sleep(2000);
                }
            });
            t.IsBackground = true; t.Start();
        }

        // Starts the voice engine without a window. It never runs twice, and it stops by itself a while after the last
        // request, so nothing here has to stop it. Asked for when the game starts this relay, and again when a line comes
        // while the engine is gone; that line is spoken by the game's own engine.
        static void Wake()
        {
            if (Exe == "" || !File.Exists(Exe)) return;
            lock (wakeGate) { if ((DateTime.UtcNow - woken).TotalSeconds < 60) return; woken = DateTime.UtcNow; }
            var t = new Thread(delegate()
            {
                try
                {
                    var si = new ProcessStartInfo(Exe, "start"); si.UseShellExecute = false; si.CreateNoWindow = true; si.WorkingDirectory = Path.GetDirectoryName(Exe);
                    using (Process p = Process.Start(si)) { p.WaitForExit(); Note("voice_engine start: " + p.ExitCode); }
                }
                catch (Exception e) { Note("voice_engine start: " + e.Message); }
            });
            t.IsBackground = true; t.Start();
        }

        static byte[] Get(string path, int wait) { return Ask("GET", path, null, wait); }
        static byte[] Ask(string how, string path, string body, int wait)
        {
            var q = (HttpWebRequest)WebRequest.Create(Url + path);
            q.Method = how; q.Proxy = null; q.Timeout = wait; q.ReadWriteTimeout = wait; q.ServicePoint.Expect100Continue = false;
            if (how == "POST")
            {
                byte[] b = new UTF8Encoding(false).GetBytes(body ?? ""); q.ContentType = "application/json"; q.ContentLength = b.Length;
                using (Stream o = q.GetRequestStream()) o.Write(b, 0, b.Length);
            }
            using (WebResponse a = q.GetResponse()) using (Stream s = a.GetResponseStream()) { var m = new MemoryStream(); s.CopyTo(m); return m.ToArray(); }
        }

        static List<string[]> Styles(string json)
        {
            var o = new List<string[]>();
            foreach (object x in (object[])new System.Web.Script.Serialization.JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(json))
            {
                var sp = (Dictionary<string, object>)x;
                foreach (object y in (object[])sp["styles"])
                {
                    var st = (Dictionary<string, object>)y; object type;
                    if (st.TryGetValue("type", out type) && (type as string) != "talk" && (type as string) != "streaming_talk") continue; // not the singing ones
                    o.Add(new[] { (string)sp["name"], (string)st["name"], st["id"].ToString() });
                }
            }
            return o;
        }

        // The rows for a line, the likeliest first: "F1#管制" (voice and the speaker's part, see Roles), "F1@1.05" (voice and
        // speed), "F1+F3" (a mix), "F1", then "F" or "M". Any row of the player's own wins over those that come with the relay.
        static readonly object rowGate = new object();
        public static string[] Row(string[] f, string part, bool own)
        {
            try
            {
                string t = Stamp(file) + "|" + Stamp(Mine);
                lock (rowGate) if (t != stamp) { mine = Table(Mine); map = Table(file); stamp = t; }
            }
            catch { }
            string v = f[3]; double mix; if (f[4] != "-" && f[4] != f[3] && Num(f[5], out mix) && mix > 0) v += "+" + f[4];
            var tables = own ? new[] { mine, map } : new[] { map };
            string any = f[3].Length > 0 ? f[3].Substring(0, 1) : ""; string[] r;
            var keys = new List<string[]> { new[] { v + "#" + part, v + "@" + f[6], v } };
            if (part == "船内") keys[0] = new[] { v + "#" + part, "F1#" + part, v + "@" + f[6] }; // a row for F1 alone means the persons with that voice
            keys.Add(new[] { f[3] + "#" + part, f[3] });
            foreach (string[] some in keys) foreach (var m in tables) foreach (string k in some) if (m.TryGetValue(k, out r)) return r;
            foreach (var m in tables) if (m.TryGetValue(any, out r)) return r;
            return null;
        }

        static string Stamp(string at) { return at != "" && File.Exists(at) ? File.GetLastWriteTimeUtc(at).Ticks.ToString() : "-"; }

        static Dictionary<string, string[]> Table(string at)
        {
            var m = new Dictionary<string, string[]>(); if (at == "" || !File.Exists(at)) return m;
            foreach (string x in File.ReadAllLines(at, Encoding.UTF8))
            {
                string[] c = x.Split('\t'); if (x.StartsWith("#") || c.Length < 2 || c[0].Trim() == "" || c[1].Trim() == "") continue;
                m[c[0].Trim()] = c;
            }
            return m;
        }

        static bool Num(string s, out double d) { return double.TryParse(s, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out d); }

        // The id of a speaker given by number or by name, with or without a style ("F30A", "f30a クリア"). Both the names of now
        // (F30A) and those before 0.4 (女性3, 女性3B) are understood, whichever the engine has. An engine without the third
        // or second voice of an age gives the one before it.
        static string Id(string who, out string name)
        {
            name = who.Trim(); int n; List<string[]> all = styles; if (all == null) return null;
            if (int.TryParse(name, out n)) { string w = name; return all.Any(x => x[2] == w) ? w : null; }
            foreach (string want in Names(name.Normalize(NormalizationForm.FormKC).Replace(" ", "")))
            {
                Func<string, bool> same = x => string.Equals(x.Replace(" ", ""), want, StringComparison.OrdinalIgnoreCase);
                string[] hit = all.FirstOrDefault(x => same(x[0] + x[1])) ?? all.FirstOrDefault(x => same(x[0]) && x[1] == "ノーマル") ?? all.FirstOrDefault(x => same(x[0]));
                if (hit != null) { name = want; return hit[2]; }
            }
            return null;
        }

        static readonly string[] ages = { "20", "25", "30", "50", "70" };
        static IEnumerable<string> Names(string want)
        {
            yield return want;
            Match a = Regex.Match(want, "^([FM])(20|25|30|50|70)([ABC]?)(?![0-9A-Z])(.*)$", RegexOptions.IgnoreCase), b = Regex.Match(want, "^([女男])性([1-5])([BC]?)(?![0-9A-Z])(.*)$", RegexOptions.IgnoreCase);
            Match m = a.Success ? a : b; if (!m.Success) yield break;
            bool woman = m.Groups[1].Value.ToUpperInvariant() == "F" || m.Groups[1].Value == "女"; string style = m.Groups[4].Value;
            int age = a.Success ? Array.IndexOf(ages, m.Groups[2].Value) : int.Parse(m.Groups[2].Value) - 1;
            for (char k = m.Groups[3].Value == "" ? 'A' : char.ToUpperInvariant(m.Groups[3].Value[0]); k >= 'A'; k--)
            {
                yield return (woman ? "F" : "M") + ages[age] + k + style;
                yield return (woman ? "女性" : "男性") + (age + 1) + (k == 'A' ? "" : k.ToString()) + style;
            }
        }

        // Who spoke it, or null when nothing has been said yet and the game's engine is to do it.
        public static string Speak(uint id, string[] f, string part, List<string> parts)
        {
            if (!up) { Wake(); return null; }
            string[] row = Row(f, part, true); if (row == null) return null;
            string name, style = Id(row[1], out name);
            if (style == null) { row = Row(f, part, false); if (row != null) style = Id(row[1], out name); } // a name in the player's table that no voice has
            if (style == null) return null;
            double speed, pitch, given;
            if (row.Length < 3 || !Num(row[2], out speed)) speed = 1;
            if (row.Length < 4 || !Num(row[3], out pitch)) pitch = 0;
            if (Num(f[6], out given) && given > 0) speed *= given;
            speed = Math.Max(0.5, Math.Min(2, speed)); pitch = Math.Max(-0.15, Math.Min(0.15, pitch));
            uint rate = 44100; bool begun = false;
            for (int i = 0; i < parts.Count; i++)
            {
                byte[] d;
                try { d = One(parts[i], style, speed, pitch, ref rate); }
                catch
                {
                    if (!begun) { up = false; return null; }
                    Emit(Frame(id, rate, 1, new byte[rate / 10 * 2]), 20 + (int)(rate / 10 * 2), id, rate, 1); // the line must have an end
                    return "自作 " + name + "（途中で失敗）";
                }
                int st = i == parts.Count - 1 ? 1 : 0;
                Emit(Frame(id, rate, (uint)st, d), 20 + d.Length, id, rate, st); begun = true;
            }
            return "自作 " + name;
        }

        static byte[] Frame(uint id, uint rate, uint state, byte[] d)
        {
            var f = new byte[20 + d.Length]; f[0] = (byte)'G'; f[1] = (byte)'U'; f[2] = (byte)'V'; f[3] = (byte)'1';
            BitConverter.GetBytes(id).CopyTo(f, 4); BitConverter.GetBytes(rate).CopyTo(f, 8); BitConverter.GetBytes((uint)(d.Length / 2)).CopyTo(f, 12); BitConverter.GetBytes(state).CopyTo(f, 16);
            d.CopyTo(f, 20); return f;
        }

        static string Set(string q, string key, string value) { return new Regex("\"" + key + "\"\\s*:\\s*[^,}]+").Replace(q, "\"" + key + "\":" + value, 1); }
        static byte[] One(string text, string style, double speed, double pitch, ref uint rate)
        {
            var c = System.Globalization.CultureInfo.InvariantCulture;
            string q = Encoding.UTF8.GetString(Ask("POST", "/audio_query?text=" + Uri.EscapeDataString(text) + "&speaker=" + style, "", 10000));
            q = Set(Set(Set(Set(q, "speedScale", speed.ToString("0.###", c)), "pitchScale", pitch.ToString("0.###", c)), "outputSamplingRate", "44100"), "outputStereo", "false");
            byte[] w = Ask("POST", "/synthesis?speaker=" + style, q, 30000);
            for (int i = 12; i + 8 <= w.Length; )
            {
                int n = BitConverter.ToInt32(w, i + 4); string k = Encoding.ASCII.GetString(w, i, 4);
                if (k == "fmt ")
                {
                    if (BitConverter.ToInt16(w, i + 10) != 1 || BitConverter.ToInt16(w, i + 22) != 16) throw new InvalidDataException();
                    rate = BitConverter.ToUInt32(w, i + 12);
                }
                if (k == "data") { n = Math.Min(n, w.Length - i - 8) & ~1; if (n <= 0) break; var d = new byte[n]; Buffer.BlockCopy(w, i + 8, d, 0, n); return d; }
                i += 8 + n + (n & 1);
            }
            throw new InvalidDataException();
        }
    }

    // The game's Mods menu is the switch: a mod without contents (id extra-voice) stands there, and the game writes the player's
    // choice into Saved/Mods/profile.json. Read again whenever the file changes. No file, no entry or an unknown form is ON.
    static class Switch
    {
        public static string Profile = ""; static string stamp = ""; static bool on = true; static readonly object gate = new object();

        public static bool On()
        {
            lock (gate)
            {
                try
                {
                    string now = Profile != "" && File.Exists(Profile) ? File.GetLastWriteTimeUtc(Profile).Ticks.ToString() : "-";
                    if (now == stamp) return on;
                    bool next = true;
                    if (now != "-")
                    {
                        string t; using (var s = new FileStream(Profile, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) using (var r = new StreamReader(s)) t = r.ReadToEnd();
                        var all = new System.Web.Script.Serialization.JavaScriptSerializer().DeserializeObject(t) as Dictionary<string, object>;
                        object mods, one, flag;
                        if (all != null && all.TryGetValue("mods", out mods) && mods is Dictionary<string, object>
                            && ((Dictionary<string, object>)mods).TryGetValue("extra-voice", out one) && one is Dictionary<string, object>
                            && ((Dictionary<string, object>)one).TryGetValue("enabled", out flag) && flag is bool) next = (bool)flag;
                    }
                    if (stamp == "" || next != on) Note("Mods menu: " + (next ? "ON" : "OFF"));
                    on = next; stamp = now;
                }
                catch { } // being written: as before until the next line
                return on;
            }
        }
    }

    // Who may be speaking. The game tells only its own voice (12 of them, shared by many persons), never a name; its seed is
    // new for every line. But the lines that are not part of a story are fixed ones, and they tell the part: the ship itself
    // (船内), a station (管制: docking, warnings, its missions), a passing ship (通信). Everything else is a person of the
    // story (人物). One voice of the game and one part always give the same speaker, so nobody changes voice in a talk.
    // lines.tsv: "part<TAB>how the line begins", read again whenever it changes.
    static class Roles
    {
        public static string List = ""; static string stamp = ""; static List<string[]> rows = new List<string[]>();

        public static string Of(string[] f)
        {
            try
            {
                string now = List != "" && File.Exists(List) ? File.GetLastWriteTimeUtc(List).Ticks.ToString() : "-";
                if (now != stamp)
                {
                    rows = now == "-" ? new List<string[]>() : File.ReadAllLines(List, Encoding.UTF8).Where(x => !x.StartsWith("#", StringComparison.Ordinal)).Select(x => x.Split('\t'))
                        .Where(x => x.Length >= 2 && x[0].Trim() != "" && x[1].Trim() != "").ToList();
                    stamp = now;
                }
            }
            catch { }
            string t = f[10].Trim();
            // The ship's own voice has one voice and one speed, which persons may have too; its reports are one short sentence.
            // The voice was F1 up to game 1.0 and is F5 since 1.1. Both are looked up under F1#船内.
            bool ship = (f[3] == "F1" || f[3] == "F5") && (f[4] == "-" || f[4] == f[3]) && f[6] == "1.05";
            foreach (string[] x in rows) if ((x[0].Trim() == "船内") == ship && t.StartsWith(x[1].Trim(), StringComparison.Ordinal)) return x[0].Trim();
            if (ship && t.Length <= 28 && t.IndexOf('…') < 0 && (t.IndexOf('。') < 0 || t.IndexOf('。') == t.Length - 1)) return "船内";
            return "人物";
        }
    }

    // The dictionaries: "words<TAB>how to say them[<TAB>remark]" a line, # for a remark. Two files: the one that comes with
    // the relay and the player's own, which wins where both have a word. Read again whenever either changes.
    static class Reading
    {
        static string stamp = ""; static List<string[]> rows = new List<string[]>();

        static string Stamp(string file) { return string.IsNullOrEmpty(file) || !File.Exists(file) ? "-" : File.GetLastWriteTimeUtc(file).Ticks.ToString(); }

        // UTF-8, UTF-16 with its mark, or Shift_JIS (what Excel and old editors save); dict.ps1 does the same.
        static List<string[]> Rows(string file)
        {
            if (Stamp(file) == "-") return new List<string[]>();
            byte[] b;
            using (var s = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) { b = new byte[s.Length]; int got; Fill(s, b, 0, b.Length, out got); }
            string t;
            if (b.Length >= 2 && b[0] == 0xFF && b[1] == 0xFE) t = Encoding.Unicode.GetString(b, 2, b.Length - 2);
            else
            {
                int skip = b.Length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
                try { t = new UTF8Encoding(false, true).GetString(b, skip, b.Length - skip); }
                catch (DecoderFallbackException) { t = Encoding.GetEncoding(932).GetString(b); }
            }
            return t.Split('\n').Select(x => x.TrimEnd(new[] { '\r' })).Where(x => !x.StartsWith("#", StringComparison.Ordinal)).Select(x => x.Split('\t'))
                .Where(x => x.Length >= 2 && x[0] != "" && x[1] != "").ToList();
        }

        public static byte[] Apply(byte[] given, string file, string mine)
        {
            try
            {
                string now = Stamp(mine) + "|" + Stamp(file);
                if (now != stamp)
                {
                    // the sort keeps the order of words of one length: the player's own come first
                    try { rows = Rows(mine).Concat(Rows(file)).OrderByDescending(x => x[0].Length).ToList(); stamp = now; }
                    catch (IOException) { } // being written: the words from before serve until the next line
                }
                string[] f = Encoding.UTF8.GetString(given).Split(new[] { '\t' }, 11);
                if (f.Length < 11 || f[0] != "say" || f[2] != "ja") return given;
                string s = f[10]; var o = new StringBuilder();
                for (int i = 0; i < s.Length; )
                {
                    string[] hit = rows.FirstOrDefault(x => string.CompareOrdinal(s, i, x[0], 0, x[0].Length) == 0);
                    if (hit != null) { o.Append(hit[1]); i += hit[0].Length; } else o.Append(s[i++]);
                }
                string q = o.ToString();
                if (q == s) return given;
                f[10] = q; return new UTF8Encoding(false).GetBytes(string.Join("\t", f));
            }
            catch { return given; }
        }
    }

    // One line cut into sentences, each a say of its own with the same id; what the engine still owes is kept in order.
    static class Pieces
    {
        class Owed { public uint Id; public bool Last; }
        static readonly LinkedList<Owed> owed = new LinkedList<Owed>();
        static uint dropped; static bool dropping;

        public static List<byte[]> Of(byte[] line, bool cut)
        {
            var one = new List<byte[]> { line };
            try
            {
                string all = Encoding.UTF8.GetString(line);
                string[] f = all.TrimEnd('\r', '\n').Split(new[] { '\t' }, 11);
                uint id; if (f.Length < 11 || f[0] != "say" || !uint.TryParse(f[1], out id)) return one;
                List<string> t = cut && f[2] == "ja" ? Cut(f[10]) : new List<string> { f[10] };
                double speed = 1;
                bool pace = cut && f[2] == "ja" && double.TryParse(f[6], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out speed);
                if (t.Count > 1 || pace)
                {
                    one = new List<byte[]>();
                    foreach (string x in t)
                    {
                        // The model gives Japanese too little time, a short sentence most of all: its end is lost.
                        if (pace) f[6] = (speed * (Letters(x) <= 16 ? 0.86 : 0.93)).ToString("0.00", System.Globalization.CultureInfo.InvariantCulture);
                        f[10] = x; one.Add(new UTF8Encoding(false).GetBytes(string.Join("\t", f) + "\n")); }
                }
                lock (owed) for (int i = 0; i < one.Count; i++) owed.AddLast(new Owed { Id = id, Last = i == one.Count - 1 });
            }
            catch { }
            return one;
        }

        static int Letters(string s) { return s.Count(char.IsLetterOrDigit); }

        public static List<string> Cut(string s)
        {
            var o = new List<string>(); var b = new StringBuilder();
            for (int i = 0; i < s.Length; i++)
            {
                b.Append(s[i]);
                bool end = "。！？!?".IndexOf(s[i]) >= 0;
                if (!end) continue;
                while (i + 1 < s.Length && "。！？!?」』）)\"”".IndexOf(s[i + 1]) >= 0) b.Append(s[++i]);
                if (Letters(b.ToString()) < 3) continue; // too short to stand alone: goes with the next
                o.Add(b.ToString().Trim()); b.Length = 0;
            }
            string rest = b.ToString().Trim();
            if (Letters(rest) >= 3 || o.Count == 0) o.Add(rest); else if (rest != "") o[o.Count - 1] += rest;
            var q = new List<string>();
            foreach (string x in o)
            {
                string y = x;
                while (y.Length > 45)
                {
                    int at = -1;
                    for (int i = Math.Min(40, y.Length - 8); i >= 12 && at < 0; i--) if ("、，；：―".IndexOf(y[i]) >= 0 && y[i + 1] != y[i]) at = i;
                    if (at < 0) break;
                    q.Add(y.Substring(0, at + 1)); y = y.Substring(at + 1).Trim();
                }
                q.Add(y);
            }
            return q;
        }

        // Which state the game is to see for this answer (0 more follows, 1 the last, other: failed); -1: keep it from the game.
        public static int State(uint id, uint state)
        {
            lock (owed)
            {
                bool mine = dropping && dropped == id;
                if (state == 0) return mine ? -1 : 0;
                if (!owed.Any(x => x.Id == id)) return (int)state;
                while (owed.First.Value.Id != id) owed.RemoveFirst();
                bool last = owed.First.Value.Last; owed.RemoveFirst();
                if (mine) { if (last) dropping = false; return -1; }
                if (last) return (int)state;
                if (state == 1) return 0;
                dropping = true; dropped = id; return (int)state;
            }
        }
    }

    static bool Fill(Stream s, byte[] b, int from, int n, out int got)
    {
        got = 0;
        while (got < n) { int k = s.Read(b, from + got, n - got); if (k <= 0) return false; got += k; }
        return true;
    }

    // The engine's answers: 20 bytes "GUV1", id, rate, samples, state, then the samples (16 bit).
    static void Answers(Stream a, Stream b)
    {
        try
        {
            while (true)
            {
                var h = new byte[20]; int got;
                if (!Fill(a, h, 0, 20, out got) || h[0] != 'G' || h[1] != 'U' || h[2] != 'V' || h[3] != '1')
                {
                    raw = true; Turn t = turn; if (t != null) t.Done.Set(); b.Write(h, 0, got); b.Flush(); Copy(a, b); return; // not what is known: hand it on as it is
                }
                uint id = BitConverter.ToUInt32(h, 4), rate = BitConverter.ToUInt32(h, 8), state = BitConverter.ToUInt32(h, 16);
                int n = checked((int)BitConverter.ToUInt32(h, 12) * 2);
                var f = new byte[20 + n]; Buffer.BlockCopy(h, 0, f, 0, 20);
                bool whole = Fill(a, f, 20, n, out got);
                if (!whole) { b.Write(f, 0, 20 + got); b.Flush(); return; }
                int st = Pieces.State(id, state);
                if (st < 0) continue;
                int len = f.Length;
                if (st != state)
                {
                    BitConverter.GetBytes((uint)st).CopyTo(f, 16);
                    if (st == 0) { len = 20 + Tail(f, rate); BitConverter.GetBytes((uint)((len - 20) / 2)).CopyTo(f, 12); }
                }
                Emit(f, len, id, rate, st);
            }
        }
        catch { }
    }

    // Between two sentences a short breath is enough: the silence after the first is cut to 0.2 s.
    static int Tail(byte[] f, uint rate)
    {
        int i = f.Length - 2;
        while (i > 20 && Math.Abs((int)BitConverter.ToInt16(f, i)) < 150) i -= 2;
        return Math.Min(f.Length - 20, i - 20 + (int)(rate / 5) * 2);
    }

        static void Save(uint id, uint rate, byte[] d)
        {
            string path; if (d.Length == 0 || !wavs.TryGetValue(id, out path)) return;
            wavs.Remove(id);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            using (var w = new BinaryWriter(File.Create(path)))
            {
                w.Write(Encoding.ASCII.GetBytes("RIFF")); w.Write(36 + d.Length); w.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
                w.Write(16); w.Write((short)1); w.Write((short)1); w.Write((int)rate); w.Write((int)rate * 2); w.Write((short)2); w.Write((short)16);
                w.Write(Encoding.ASCII.GetBytes("data")); w.Write(d.Length); w.Write(d);
            }
            // only files this program named: yyyyMMdd_HHmmss_fff_<id>.wav
            var old = new DirectoryInfo(Path.GetDirectoryName(path)).GetFiles("????????_??????_???_*.wav").OrderByDescending(x => x.Name).Skip(Math.Max(1, keepWav));
            foreach (FileInfo x in old) x.Delete();
        }
}
