// Single-instance launcher for mpv on Windows.
//
// mpv-single-register.ps1 makes it the command of mpv's own file types, so a
// file opened from Explorer comes here instead of starting another mpv.
//
// Where a file goes: local files share a window, streams keep their own. Every
// mpv this launcher starts has its own pipe (mpv-single-<id>); a file goes to
// the front-most of them - the window used last - that plays a local file or
// nothing. A window playing a stream (any URL: HLS, YouTube, ...) is never
// taken over, and FastStream's mpv has no such pipe at all. No such window: a
// new mpv. Ctrl held at launch, or --new-window: always a new mpv.
//
// The hand-off goes to the mpv's single-instance.lua (script-message-to
// single_instance open ...): what plays there plays on, and two corner banners
// ask whether the new file plays here or in a new window - it starts this
// launcher with --new-window for that: the new mpv plays in front. Never
// minimized from its start: such a window has no size, mpv's Vulkan output
// cannot start in it, and mpv ends the file. An mpv without the script (an
// older config, a test) gets plain loadfile commands.
//
// Several files marked in Explorer and opened: Explorer starts one launcher per
// file, one after the other within milliseconds (100 files: 0.7 s, at most 35 ms
// apart with every core busy, measured 2026-12-31), and the launchers run in any
// order. The first to run collects the files of the others in a small shared
// memory block, until every launcher started with it has brought its file and
// QuietMs have passed since the last one started. Then it opens them all in one
// go, in Explorer's order: one mpv, one playlist of exactly the marked files (a
// file alone gets its folder behind it, autoload.lua). A launcher that comes
// after that, but within TogetherMs of the one before it, still appends its file
// there; one opened later picks its window anew and replaces what plays - also
// while an mpv is still starting. Without the registration's MultiSelectModel
// Explorer opens at most 15 marked files, with it 100; past that it offers no
// Open at all (measured as well).
//
// The window raised after a hand-off is the one of the mpv behind the pipe
// (GetNamedPipeServerProcessId), not the first process named mpv with a window,
// which with a second mpv open (FastStream's, a Ctrl one) could bring that one
// forward while the file played in the other.
//
// For the tests: MPV_SINGLE_RAISE_LOG names a file the launcher writes the
// process id it would raise into, raising nothing; MPV_SINGLE_PIPE_PREFIX
// gives their mpv players pipes of their own, which the launcher of a file
// opened from Explorer meanwhile never sees (nor they the owner's mpv);
// MPV_SINGLE_CTRL=1 stands for Ctrl held (no key press can be sent).
//
// Rebuild after editing, and commit both (the exe carries this file as a resource, and the
// static tier checks it is this very text):
//   C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:winexe /resource:mpv-single.cs /out:mpv-single.exe mpv-single.cs
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.IO.Pipes;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32.SafeHandles;

static class MpvSingle
{
    [DllImport("user32.dll")]
    static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    static extern bool IsIconic(IntPtr hWnd);

    [DllImport("dwmapi.dll")]
    static extern int DwmGetWindowAttribute(IntPtr hWnd, int attribute, out int value, int size);

    const int DWMWA_CLOAKED = 14;

    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint serverProcessId);

    // WIN32_FIND_DATA. Its times are FILETIMEs, two 32-bit halves each: as
    // longs they would be 8-byte aligned, and the padding shifts the name.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct FindData
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint SizeHigh, SizeLow, Reserved0, Reserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
        public string ShortName;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr FindFirstFile(string pattern, out FindData data);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool FindNextFile(IntPtr find, out FindData data);

    [DllImport("kernel32.dll")]
    static extern bool FindClose(IntPtr find);

    const int VK_CONTROL = 0x11;
    const int SW_RESTORE = 9;
    // every mpv this launcher starts listens on PipePrefix-<id>; a plain
    // PipePrefix is the one pipe of an mpv an older launcher started
    static readonly string PipePrefix = Environment.GetEnvironmentVariable("MPV_SINGLE_PIPE_PREFIX") ?? "mpv-single";
    // the Lua script that takes the hand-off (single-instance.lua)
    const string ScriptName = "single_instance";
    // Two locks and the burst, per Windows session; named after the pipes, so the
    // tests' launchers share nothing with the owner's. The first lock is held for
    // moments, around the burst; the second while a burst is opened.
    static readonly string BurstLock = "Local\\" + PipePrefix + "-launch";
    static readonly string OpenLock = "Local\\" + PipePrefix + "-open";
    static readonly string BurstName = "Local\\" + PipePrefix + "-marked";
    // a launcher that waits longer than this for a lock gives its file its own
    // mpv rather than race the others for the playlist
    const int GateWaitMs = 60000;
    // launchers started this close together were opened together
    const int TogetherMs = 1000;
    // a burst is complete when none was started for this long: over twice the longest
    // gap measured, and what opening a single file waits at most
    const int QuietMs = 80;
    // ... once a second one has come: no single file waits for this
    const int BurstQuietMs = 250;
    // how long the first launcher waits for one that was started with it but has
    // not brought its file (a busy PC took 4 s to run the last of 100)
    const int StragglerMs = 10000;
    // how long a launcher stays after its files went out, so that one of the same
    // burst that comes late still finds where they went
    const int HoldMs = 700;
    // how long the launcher that started mpv waits for mpv's pipe
    const int PipeWaitMs = 20000;
    // how long a file waits for the pipe of the mpv its burst went to, which is
    // there or about to be; any other mpv is asked only if it is there at once
    const int BurstPipeMs = 3000;
    // how long an mpv may take to answer a request on its pipe; one that does
    // not answer is busy or hung, and gets no file
    const int ReplyMs = 1500;

    static int requestId;

    [STAThread]
    static void Main(string[] argv)
    {
        bool newWindow = false;
        string start = null;
        int first = 0;
        for (; first < argv.Length; first++)
        {
            string a = argv[first];
            if (a == "--")
            {
                first++;
                break;
            }
            if (a == "--new-window")
                newWindow = true;
            // the paused, minimized window an older single-instance.lua asks for
            // (mpv quits in it): taken, and the window plays
            else if (a == "--paused")
                continue;
            else if (a.StartsWith("--start=", StringComparison.Ordinal) && Regex.IsMatch(a.Substring(8), @"^\d+(\.\d+)?$"))
                start = a.Substring(8);
            else
                break;
        }
        var files = new string[argv.Length - first];
        Array.Copy(argv, first, files, 0, files.Length);
        if (files.Length == 0)
            return;

        string launcher = Assembly.GetExecutingAssembly().Location;
        string mpvCom = Path.Combine(Path.GetDirectoryName(launcher), "mpv.com");

        // The banner's way out (single-instance.lua): its own mpv at once, never
        // part of a burst - a click on the banner within TogetherMs of the open
        // would otherwise send the file back into the window it is leaving.
        if (newWindow)
        {
            Burst.BringsNothing();
            string pipe = NewPipeName();
            OpenNew(mpvCom, files, start, pipe, launcher);
            RaiseWhenShown(pipe);
            return;
        }

        bool ctrlHeld = (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0 ||
            Environment.GetEnvironmentVariable("MPV_SINGLE_CTRL") == "1";
        long started = Process.GetCurrentProcess().StartTime.ToUniversalTime().Ticks;
        using (var burst = new Burst(BurstName, BurstLock))
        using (var opening = new Mutex(false, OpenLock))
        {
            long newest = started;
            Burst.Role role = burst.Join(files, started, ctrlHeld);
            if (role == Burst.Role.Joined)
                return;
            if (role == Burst.Role.First)
                files = burst.Collect(out started, out newest, out ctrlHeld);
            if (role == Burst.Role.None || !Take(opening, GateWaitMs))
            {
                // others still hold the lock: neither the burst nor a running mpv's
                // playlist is this one's to touch
                OpenNew(mpvCom, files, null, NewPipeName(), launcher);
                return;
            }
            try
            {
                int server = 0;
                string target = null;
                // A Ctrl file joins only a burst opened with Ctrl (its new window), a
                // plain file only a plain one: a file Ctrl-opened right after another
                // was opened gets a new window, not the other's playlist.
                string before = burst.PipeBefore(started, ctrlHeld);
                if (before != null && HandOff(before, files, "append", launcher, out server))
                    target = before;
                // Ctrl: a new window for these files
                if (target == null && !ctrlHeld)
                {
                    string found = FindTarget();
                    if (found != null && HandOff(found, files, "replace", launcher, out server))
                        target = found;
                }
                if (target != null)
                {
                    burst.Went(target, ctrlHeld, started, newest);
                    // Handing the playlist to the running mpv is only half the job.
                    // Without this the file starts playing behind whatever window the
                    // user was looking at, which reads as "nothing happened". mpv's
                    // IPC has no raise command, so do it from here: this process was
                    // just started by the user's own click, so it still holds the
                    // foreground rights Windows would deny mpv itself.
                    RaiseRunningInstance(server);
                }
                else
                {
                    string pipe = NewPipeName();
                    burst.Went(pipe, ctrlHeld, started, newest);
                    OpenNew(mpvCom, files, null, pipe, launcher);
                }
            }
            finally
            {
                opening.ReleaseMutex();
            }
            Thread.Sleep(HoldMs);
        }
    }

    static bool Take(Mutex mutex, int ms)
    {
        try
        {
            return mutex.WaitOne(ms);
        }
        catch (AbandonedMutexException)
        {
            // a launcher that held it died: it is ours now
            return true;
        }
    }

    // The files opened together, in memory the launchers share. It exists while one
    // of them runs. All numbers are at fixed places, the files one after the other
    // from FilesAt: process id, start time, how many files, each a length and UTF-16.
    sealed class Burst : IDisposable
    {
        public enum Role { None, First, Joined }

        // 100 files (Explorer's most) with the longest path Windows has
        const int Size = 8 * 1024 * 1024;
        const int CollectorAt = 0; // process id of the launcher that collects, 0: none does
        const int CtrlAt = 4;
        const int CountAt = 8;
        const int EndAt = 12;
        const int NewestAt = 16; // start time of the last launcher of the burst being collected
        const int OldestAt = 24; // ... of the first
        const int WentNewestAt = 32; // the same of the burst that went out last, and where it went
        const int WentOldestAt = 40;
        const int WentCtrlAt = 48;
        const int WentPipeAt = 52;
        const int PipeChars = 64;
        const int FilesAt = 256;

        readonly MemoryMappedFile map;
        readonly MemoryMappedViewAccessor view;
        readonly Mutex gate;
        readonly int self = Process.GetCurrentProcess().Id;

        public Burst(string name, string lockName)
        {
            gate = new Mutex(false, lockName);
            map = MemoryMappedFile.CreateOrOpen(name, Size);
            view = map.CreateViewAccessor();
        }

        public void Dispose()
        {
            view.Dispose();
            map.Dispose();
            gate.Dispose();
        }

        // Whether a launcher started with the burst whose launchers started between
        // these two times (100 take about a second).
        static bool Together(long started, long oldest, long newest)
        {
            long near = TimeSpan.FromMilliseconds(TogetherMs).Ticks;
            return started >= oldest - near && started <= newest + near;
        }

        // Brings this launcher's files into the burst: First collects it, Joined is
        // done, None got no turn.
        public Role Join(string[] files, long started, bool ctrl)
        {
            var clock = Stopwatch.StartNew();
            while (clock.ElapsedMilliseconds < GateWaitMs)
            {
                if (!Take(gate, GateWaitMs))
                    return Role.None;
                try
                {
                    int collector = view.ReadInt32(CollectorAt);
                    bool collecting = collector != 0;
                    if (!collecting)
                    {
                        view.Write(CountAt, 0);
                        view.Write(EndAt, FilesAt);
                        view.Write(NewestAt, started);
                        view.Write(OldestAt, started);
                    }
                    else if (!Together(started, view.ReadInt64(OldestAt), view.ReadInt64(NewestAt)))
                        // another burst: this one's turn comes when that one is collected
                        collecting = Runs(collector);
                    else
                        collecting = false;
                    if (!collecting)
                    {
                        if (!Add(files, started))
                            return Role.None;
                        // Ctrl let go while Explorer still starts them: the first one says
                        if (started <= view.ReadInt64(OldestAt))
                            view.Write(CtrlAt, ctrl ? 1 : 0);
                        view.Write(NewestAt, Math.Max(started, view.ReadInt64(NewestAt)));
                        view.Write(OldestAt, Math.Min(started, view.ReadInt64(OldestAt)));
                        // one that died collecting: its files are still here
                        if (collector != 0 && Runs(collector))
                            return Role.Joined;
                        view.Write(CollectorAt, self);
                        return Role.First;
                    }
                }
                finally
                {
                    gate.ReleaseMutex();
                }
                Thread.Sleep(20);
            }
            return Role.None;
        }

        static bool Runs(int id)
        {
            try
            {
                using (var p = Process.GetProcessById(id))
                    return !p.HasExited;
            }
            catch
            {
                return false;
            }
        }

        bool Add(string[] files, long started)
        {
            int at = view.ReadInt32(EndAt);
            int need = 16;
            foreach (string f in files)
                need += 4 + 2 * f.Length;
            if (at + need > Size)
                return false;
            view.Write(at, self);
            view.Write(at + 4, started);
            view.Write(at + 12, files.Length);
            at += 16;
            foreach (string f in files)
            {
                view.Write(at, f.Length);
                view.WriteArray(at + 4, f.ToCharArray(), 0, f.Length);
                at += 4 + 2 * f.Length;
            }
            view.Write(EndAt, at);
            view.Write(CountAt, view.ReadInt32(CountAt) + 1);
            return true;
        }

        // Waits until the burst is complete and takes it, in Explorer's order; first
        // and last: the start times of its first and last launcher; ctrl: whether it
        // was opened with Ctrl held.
        public string[] Collect(out long first, out long last, out bool ctrl)
        {
            var clock = Stopwatch.StartNew();
            int had = 0;
            bool complete = false;
            while (true)
            {
                var here = new HashSet<int>();
                long[] starts;
                string[][] files;
                // the others have gone: their files are this one's to open, however long it takes
                while (!Take(gate, GateWaitMs))
                    continue;
                try
                {
                    int count = ReadAll(here, out starts, out files);
                    first = view.ReadInt64(OldestAt);
                    last = view.ReadInt64(NewestAt);
                    ctrl = view.ReadInt32(CtrlAt) != 0;
                    if (complete && count == had)
                    {
                        BringsNothing();
                        view.Write(CollectorAt, 0);
                        return InOrder(starts, files);
                    }
                    if (count != had)
                        clock.Restart();
                    had = count;
                }
                finally
                {
                    gate.ReleaseMutex();
                }
                // looked for without the lock: the others need it to bring their files
                int quiet = had > 1 ? BurstQuietMs : QuietMs;
                // (the PC's clock can be set back meanwhile: StragglerMs ends the wait by itself)
                complete = clock.ElapsedMilliseconds >= StragglerMs ||
                    (DateTime.UtcNow.Ticks - last >= TimeSpan.FromMilliseconds(quiet).Ticks &&
                    !OthersToCome(here, first, last));
                if (!complete)
                    Thread.Sleep(10);
            }
        }

        // A launcher that still runs but has no file to bring says so with a mutex of
        // this name: one that opens its burst, or a banner's new window.
        static Mutex nothing;

        public static void BringsNothing()
        {
            nothing = new Mutex(false, BurstLock + "-" + Process.GetCurrentProcess().Id);
        }

        static bool HasNothing(int id)
        {
            Mutex mark;
            if (!Mutex.TryOpenExisting(BurstLock + "-" + id, out mark))
                return false;
            mark.Dispose();
            return true;
        }

        // whether a launcher started with this burst has not brought its file yet
        static bool OthersToCome(HashSet<int> here, long oldest, long newest)
        {
            using (var me = Process.GetCurrentProcess())
                foreach (var p in Process.GetProcessesByName(me.ProcessName))
                    using (p)
                    {
                        try
                        {
                            if (!here.Contains(p.Id) && p.SessionId == me.SessionId && !p.HasExited &&
                                Together(p.StartTime.ToUniversalTime().Ticks, oldest, newest) && !HasNothing(p.Id))
                                return true;
                        }
                        catch
                        {
                            // it ended meanwhile
                        }
                    }
            return false;
        }

        int ReadAll(HashSet<int> ids, out long[] starts, out string[][] files)
        {
            int count = view.ReadInt32(CountAt);
            starts = new long[count];
            files = new string[count][];
            int at = FilesAt;
            for (int i = 0; i < count; i++)
            {
                ids.Add(view.ReadInt32(at));
                starts[i] = view.ReadInt64(at + 4);
                files[i] = new string[view.ReadInt32(at + 12)];
                at += 16;
                for (int k = 0; k < files[i].Length; k++)
                {
                    var name = new char[view.ReadInt32(at)];
                    view.ReadArray(at + 4, name, 0, name.Length);
                    files[i][k] = new string(name);
                    at += 4 + 2 * name.Length;
                }
            }
            return count;
        }

        static string[] InOrder(long[] starts, string[][] files)
        {
            Array.Sort(starts, files);
            var all = new List<string>();
            foreach (var f in files)
                all.AddRange(f);
            // one launcher that got several files at once was given their order
            return all.Count == files.Length ? AsShown(all.ToArray()) : all.ToArray();
        }

        // The pipe the last burst went to, when a launcher started then belongs to it.
        public string PipeBefore(long started, bool ctrl)
        {
            int n = view.ReadUInt16(WentPipeAt);
            if (n == 0 || n > PipeChars || (view.ReadInt32(WentCtrlAt) != 0) != ctrl ||
                !Together(started, view.ReadInt64(WentOldestAt), view.ReadInt64(WentNewestAt)))
                return null;
            var name = new char[n];
            view.ReadArray(WentPipeAt + 2, name, 0, n);
            return new string(name);
        }

        // Under the opening lock, as PipeBefore: where this launcher's burst goes.
        public void Went(string pipe, bool ctrl, long oldest, long newest)
        {
            view.Write(WentOldestAt, oldest);
            view.Write(WentNewestAt, newest);
            view.Write(WentCtrlAt, ctrl ? 1 : 0);
            view.Write(WentPipeAt, (ushort)pipe.Length);
            view.WriteArray(WentPipeAt + 2, pipe.ToCharArray(), 0, pipe.Length);
        }
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    static extern int StrCmpLogicalW(string a, string b);

    // Explorer hands the marked files over from the focused one on - after marking
    // downwards that is the last - and around: 5 8 2. Where the names show that the
    // window sorts by name (either way, extensions shown or hidden), they go back to
    // the order it shows: 2 5 8. Sorted by anything else they stay as they came. Any
    // three names fit one way or the other: few files that fit A to Z are put so, Z
    // to A takes four.
    static string[] AsShown(string[] files)
    {
        int n = files.Length;
        foreach (int way in n < 4 ? new[] { 1 } : new[] { 1, -1 })
            foreach (bool extension in new[] { true, false })
            {
                var names = Array.ConvertAll(files, f => extension ? Path.GetFileName(f) : Path.GetFileNameWithoutExtension(f));
                int breaks = 0;
                int start = 0;
                for (int i = 0; i < n; i++)
                    if (StrCmpLogicalW(names[i], names[(i + 1) % n]) * way > 0)
                    {
                        breaks++;
                        start = (i + 1) % n;
                    }
                if (breaks != 1)
                    continue;
                var shown = new string[n];
                for (int i = 0; i < n; i++)
                    shown[i] = files[(start + i) % n];
                return shown;
            }
        return files;
    }

    static string NewPipeName()
    {
        return PipePrefix + "-" + Guid.NewGuid().ToString("N").Substring(0, 12);
    }

    // The pipes of the mpv players this launcher started (\\.\pipe\ lists them
    // like files).
    static List<string> ListPipes()
    {
        var pipes = new List<string>();
        FindData data;
        IntPtr find = FindFirstFile(@"\\.\pipe\*", out data);
        if (find == new IntPtr(-1))
            return pipes;
        try
        {
            do
            {
                string n = data.Name;
                if (n == PipePrefix || n.StartsWith(PipePrefix + "-", StringComparison.Ordinal))
                    pipes.Add(n);
            } while (FindNextFile(find, out data));
        }
        finally
        {
            FindClose(find);
        }
        return pipes;
    }

    // The pipe of the window to play a local file in: the front-most mpv window
    // (the one used last) that plays a local file or nothing, and is not minimized -
    // a minimized window keeps its place in the z-order, but it was put away; null
    // for none. Only when every one is minimized does the front-most of them get it
    // (RaiseRunningInstance restores it), and one on another virtual desktop only
    // when no window is on this one.
    static string FindTarget()
    {
        var local = new Dictionary<uint, string>();
        string windowless = null;
        foreach (string pipe in ListPipes())
        {
            uint pid;
            string path;
            if (!Probe(pipe, out pid, out path) || IsStream(path))
                continue;
            local[pid] = pipe;
            if (windowless == null)
                windowless = pipe;
        }
        if (local.Count == 0)
            return null;
        string front = null;
        string minimized = null;
        string elsewhere = null;
        // EnumWindows walks the top-level windows front to back
        EnumWindows((h, _) =>
        {
            uint pid;
            string pipe;
            int cloaked;
            if (!IsWindowVisible(h))
                return true;
            GetWindowThreadProcessId(h, out pid);
            if (!local.TryGetValue(pid, out pipe))
                return true;
            // "visible" also on another virtual desktop, where Windows cloaks it: a file
            // sent there plays where nobody sees it
            if (DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, 4) == 0 && cloaked != 0)
            {
                if (elsewhere == null)
                    elsewhere = pipe;
                return true;
            }
            if (!IsIconic(h))
            {
                front = pipe;
                return false;
            }
            if (minimized == null)
                minimized = pipe;
            return true;
        }, IntPtr.Zero);
        // none shows a window (an mpv starting, a null video output): any of them
        return front ?? minimized ?? elsewhere ?? windowless;
    }

    // A URL is a stream (HLS, YouTube, av://, ...), and so is a FastStream stream mpv plays
    // from the files its helper wrote (<temp>\faststream-mpv-hls-*\master.m3u8 or <n>.m3u8:
    // a local path, AGENTS.md); another path, file:// or nothing (idle) is local.
    static bool IsStream(string path)
    {
        if (path == null)
            return false;
        if (Regex.IsMatch(path, @"[\\/]faststream-mpv-hls-[^\\/]*[\\/][^\\/]*\.m3u8$", RegexOptions.IgnoreCase))
            return true;
        return Regex.IsMatch(path, @"^[A-Za-z][A-Za-z0-9+.\-]*://") &&
            !path.StartsWith("file://", StringComparison.OrdinalIgnoreCase);
    }

    // What the mpv behind a pipe plays (null: nothing) and its process id;
    // false when it does not answer.
    static bool Probe(string pipeName, out uint pid, out string path)
    {
        pid = 0;
        path = null;
        try
        {
            using (var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous))
            {
                pipe.Connect(250);
                if (!GetNamedPipeServerProcessId(pipe.SafePipeHandle, out pid))
                    pid = 0;
                string reply = Request(pipe, "[\"get_property\",\"path\"]");
                if (reply == null)
                    return false;
                // no file: "error":"property unavailable" and no data
                path = JsonString(reply, "data");
                return true;
            }
        }
        catch
        {
            return false;
        }
    }

    // Sends one command (a JSON array) and returns mpv's reply line to it, or
    // null when none came within ReplyMs. mpv also writes its events to every
    // client; they carry no request_id of ours.
    static string Request(NamedPipeClientStream pipe, string command)
    {
        int id = ++requestId + 100;
        byte[] bytes = new UTF8Encoding(false).GetBytes("{\"command\":" + command + ",\"request_id\":" + id + "}\n");
        pipe.Write(bytes, 0, bytes.Length);
        pipe.Flush();
        var reader = new StreamReader(pipe, new UTF8Encoding(false));
        var mine = new Regex("\"request_id\"\\s*:\\s*" + id + "\\b");
        var clock = Stopwatch.StartNew();
        while (true)
        {
            int left = ReplyMs - (int)clock.ElapsedMilliseconds;
            if (left <= 0)
                return null;
            var line = reader.ReadLineAsync();
            if (!line.Wait(left) || line.Result == null)
                return null;
            if (mine.IsMatch(line.Result))
                return line.Result;
        }
    }

    // The string value of a top-level field of mpv's JSON reply; null when the
    // field is missing or not a string.
    static string JsonString(string json, string field)
    {
        var m = Regex.Match(json, "\"" + field + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
        if (!m.Success)
            return null;
        return Regex.Replace(m.Groups[1].Value, @"\\(u[0-9a-fA-F]{4}|.)", e =>
        {
            string s = e.Groups[1].Value;
            switch (s[0])
            {
                case 'u': return ((char)Convert.ToInt32(s.Substring(1), 16)).ToString();
                case 'n': return "\n";
                case 'r': return "\r";
                case 't': return "\t";
                case 'b': return "\b";
                case 'f': return "\f";
                default: return s;
            }
        });
    }

    // Until the mpv just started answers on its pipe (or exits): the next
    // launcher of a burst must find it, not start another one.
    static void WaitForPipe(Process mpv, string pipeName)
    {
        var clock = Stopwatch.StartNew();
        while (clock.ElapsedMilliseconds < PipeWaitMs)
        {
            if (mpv == null || mpv.HasExited)
                return;
            try
            {
                using (var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.Out))
                {
                    pipe.Connect(100);
                    return;
                }
            }
            catch
            {
                Thread.Sleep(50);
            }
        }
    }

    // mode: "replace" what plays, or "append" (the rest of a burst); server: the
    // id of the mpv process behind the pipe, 0 when Windows does not say
    static bool HandOff(string pipeName, string[] files, string mode, string launcher, out int server)
    {
        server = 0;
        try
        {
            using (var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous))
            {
                pipe.Connect(mode == "append" ? BurstPipeMs : 250);
                uint id;
                if (GetNamedPipeServerProcessId(pipe.SafePipeHandle, out id))
                    server = (int)id;
                var cmd = new StringBuilder("[\"script-message-to\",\"" + ScriptName + "\",\"open\",\"")
                    .Append(mode).Append("\",\"").Append(JsonEscape(launcher)).Append('"');
                foreach (string f in files)
                    cmd.Append(",\"").Append(JsonEscape(f)).Append('"');
                cmd.Append(']');
                string reply = Request(pipe, cmd.ToString());
                // No answer in time: mpv is busy and runs the message when it
                // gets to it - sending loadfile as well would play the file twice.
                if (reply == null || reply.Contains("\"error\":\"success\""))
                    return true;
                // no such script (an older config): mpv's own commands
                var sb = new StringBuilder();
                for (int i = 0; i < files.Length; i++)
                {
                    string flag = i == 0 && mode == "replace" ? "replace" : "append";
                    sb.Append("{\"command\":[\"loadfile\",\"")
                      .Append(JsonEscape(files[i]))
                      .Append("\",\"")
                      .Append(flag)
                      .Append("\"]}\n");
                }
                byte[] bytes = new UTF8Encoding(false).GetBytes(sb.ToString());
                pipe.Write(bytes, 0, bytes.Length);
                pipe.Flush();
                pipe.WaitForPipeDrain();
                return true;
            }
        }
        catch
        {
            return false;
        }
    }

    // server: the mpv that got the file; 0 (Windows did not say which) falls
    // back to the first mpv with a window
    static void RaiseRunningInstance(int server)
    {
        try
        {
            string log = Environment.GetEnvironmentVariable("MPV_SINGLE_RAISE_LOG");
            if (!string.IsNullOrEmpty(log))
            {
                File.WriteAllText(log, server.ToString());
                return;
            }
            Process[] candidates = server > 0
                ? new[] { Process.GetProcessById(server) }
                : Process.GetProcessesByName("mpv");
            foreach (var p in candidates)
            {
                IntPtr h = p.MainWindowHandle;
                if (h == IntPtr.Zero)
                    continue;
                if (IsIconic(h))
                    ShowWindow(h, SW_RESTORE);
                SetForegroundWindow(h);
                return;
            }
        }
        catch
        {
            // Best effort only. The file is already loading either way, so a
            // failure here must never become a visible error.
        }
    }

    // A new window opened from another mpv's banner: mpv.com hands the start to
    // mpv.exe, which may not take the foreground itself; this launcher, started
    // by the mpv just clicked, may give it.
    static void RaiseWhenShown(string pipeName)
    {
        int server = 0;
        try
        {
            using (var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.Out))
            {
                pipe.Connect(250);
                uint id;
                if (GetNamedPipeServerProcessId(pipe.SafePipeHandle, out id))
                    server = (int)id;
            }
            var clock = Stopwatch.StartNew();
            while (server > 0 && clock.ElapsedMilliseconds < 5000 &&
                Process.GetProcessById(server).MainWindowHandle == IntPtr.Zero)
                Thread.Sleep(100);
        }
        catch
        {
            return;
        }
        if (server > 0)
            RaiseRunningInstance(server);
    }

    // A new mpv for the files: once it answers on its pipe it gets those that did
    // not fit on its command line, tried for as long as it runs and is not ready.
    static void OpenNew(string mpvCom, string[] files, string start, string pipe, string launcher)
    {
        Process mpv = LaunchNewInstance(mpvCom, files, start, pipe);
        WaitForPipe(mpv, pipe);
        string[] rest = Rest(files);
        int server;
        var clock = Stopwatch.StartNew();
        while (rest.Length > 0 && !HandOff(pipe, rest, "append", launcher, out server) &&
            mpv != null && !mpv.HasExited && clock.ElapsedMilliseconds < GateWaitMs)
            Thread.Sleep(100);
    }

    // How many of the files fit on mpv's command line (Windows takes 32767
    // characters); the first always counts.
    static int Fitting(string[] files)
    {
        int length = 1000; // mpv.com's own path and the options
        for (int i = 0; i < files.Length; i++)
        {
            length += QuoteArg(files[i]).Length + 1;
            if (length > 32000 && i > 0)
                return i;
        }
        return files.Length;
    }

    static string[] Rest(string[] files)
    {
        int n = Fitting(files);
        var rest = new string[files.Length - n];
        Array.Copy(files, n, rest, 0, rest.Length);
        return rest;
    }

    // start: the first file's start position in seconds (a file that already
    // played a while in the window it leaves), as a per-file option so the
    // files handed to this mpv later start at their beginning. The files that do
    // not fit on the command line (Rest) are the caller's to append.
    static Process LaunchNewInstance(string mpvCom, string[] files, string start, string pipeName)
    {
        // mpv.exe started from Explorer runs as a GUI program (pseudo-gui: a
        // window at once, also for a song without a picture); through mpv.com's
        // console it would not, so it is asked for.
        var sb = new StringBuilder("--player-operation-mode=pseudo-gui --input-ipc-server=\\\\.\\pipe\\").Append(pipeName).Append(' ');
        int fitting = Fitting(files);
        for (int i = 0; i < fitting; i++)
        {
            if (i == 0 && start != null)
                sb.Append("--{ --start=").Append(start).Append(' ').Append(QuoteArg(files[i])).Append(" --} ");
            else
                sb.Append(QuoteArg(files[i])).Append(' ');
        }

        var psi = new ProcessStartInfo
        {
            FileName = mpvCom,
            Arguments = sb.ToString().Trim(),
            UseShellExecute = false,
            // mpv.com is a console binary and this launcher is a winexe, so
            // without this Windows allocates a fresh console for every single
            // launch - a black box flashing up on each opened file.
            CreateNoWindow = true,
        };
        return Process.Start(psi);
    }

    // Quote one argument the way CommandLineToArgvW (and therefore mpv) parses
    // it back. The naive version - wrap in quotes, escape any embedded quote -
    // breaks on a path ending in a backslash, which Explorer hands out for
    // directories: "C:\Videos\" escapes its own closing quote and swallows the
    // rest of the command line. Backslashes are only special immediately
    // before a quote, where each one has to be doubled.
    static string QuoteArg(string s)
    {
        var sb = new StringBuilder("\"");
        int backslashes = 0;
        foreach (char c in s)
        {
            if (c == '\\')
            {
                backslashes++;
                continue;
            }
            if (c == '"')
                sb.Append('\\', backslashes * 2 + 1).Append('"');
            else
                sb.Append('\\', backslashes).Append(c);
            backslashes = 0;
        }
        // Trailing run: doubled so it stays literal instead of escaping the
        // closing quote appended right after it.
        sb.Append('\\', backslashes * 2).Append('"');
        return sb.ToString();
    }

    static string JsonEscape(string s)
    {
        var sb = new StringBuilder();
        foreach (char c in s)
        {
            if (c == '\\' || c == '"')
                sb.Append('\\').Append(c);
            else if (c < 0x20)
                sb.Append("\\u").Append(((int)c).ToString("x4"));
            else
                sb.Append(c);
        }
        return sb.ToString();
    }
}
