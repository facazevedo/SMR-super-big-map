// Super Big Map native height patch helper (Steam 1.2 only).
//
// Installs per-map uniform-Z detours into a running Surviving Mars Relaunched process. The detours come
// from a text profile generated offline (gen_caves.py + mkprofile.py) and gated by the SHA-256 of the
// game's executable: an unknown executable is refused and nothing is written.
//
//   sbm_height_patch.exe enable <width> <height> [--probe x,y,v ...] [--pid N] --
//       install the detours (if needed) and bind them to the rendered map's terrain, which must be
//       <width> x <height> vertices and hold the raw height v at each probed vertex (x, y); every other
//       terrain keeps reading raw heights.
//   sbm_height_patch.exe disable [--pid N] --
//       unregister the size and restore every original instruction (uninstall).
//   sbm_height_patch.exe status [--pid N] --
//
// Without --pid the target is the game process among the helper's ancestors (the game launches it).
// The trailing "--" ends the helper's arguments; anything after it is ignored.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading;

namespace SuperBigMap.HeightPatch
{
    internal static class Native
    {
        internal const uint ProcessAll = 0x0008 | 0x0010 | 0x0020 | 0x0400 | 0x1000;
        internal const uint ThreadSuspendResume = 0x0002, ThreadGetContext = 0x0008, ThreadQuery = 0x0040;
        internal const uint MemCommit = 0x1000, MemReserve = 0x2000;
        internal const uint PageExecuteReadWrite = 0x40;
        internal const uint Th32csSnapProcess = 0x2, Th32csSnapThread = 0x4;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct ProcessEntry32
        {
            internal uint dwSize, cntUsage, th32ProcessID;
            internal IntPtr th32DefaultHeapID;
            internal uint th32ModuleID, cntThreads, th32ParentProcessID;
            internal int pcPriClassBase;
            internal uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] internal string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ThreadEntry32
        {
            internal uint dwSize, cntUsage, th32ThreadID, th32OwnerProcessID;
            internal int tpBasePri, tpDeltaPri;
            internal uint dwFlags;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")]
        internal static extern bool Process32First(IntPtr snap, ref ProcessEntry32 e);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")]
        internal static extern bool Process32Next(IntPtr snap, ref ProcessEntry32 e);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool Thread32First(IntPtr snap, ref ThreadEntry32 e);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool Thread32Next(IntPtr snap, ref ThreadEntry32 e);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr OpenThread(uint access, bool inherit, uint tid);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern uint SuspendThread(IntPtr thread);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern uint ResumeThread(IntPtr thread);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetThreadContext(IntPtr thread, IntPtr context);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool ReadProcessMemory(IntPtr p, IntPtr addr, byte[] buf, UIntPtr size, out UIntPtr read);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool WriteProcessMemory(IntPtr p, IntPtr addr, byte[] buf, UIntPtr size, out UIntPtr written);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool VirtualProtectEx(IntPtr p, IntPtr addr, UIntPtr size, uint prot, out uint old);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr VirtualAllocEx(IntPtr p, IntPtr addr, UIntPtr size, uint type, uint prot);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool FlushInstructionCache(IntPtr p, IntPtr addr, UIntPtr size);
    }

    internal sealed class Site
    {
        internal string Kind;
        internal long Rva, BackRva;
        internal int Length, Cave, BackFixup;
        internal byte[] Original;
    }

    internal sealed class Redirect
    {
        internal long Rva;
        internal int Length, DispOff;
        internal string Field;
        internal byte[] Original;
    }

    internal sealed class Profile
    {
        internal string Exe, Sha256;
        internal int DataSize, AllocSize;
        internal uint RScaleBits;
        internal long RenderTerrainRva;
        internal readonly Dictionary<string, int> Fields = new Dictionary<string, int>();
        internal readonly List<Site> Sites = new List<Site>();
        internal readonly List<Redirect> Redirects = new List<Redirect>();
        internal readonly List<KeyValuePair<int, long>> ImageFixups = new List<KeyValuePair<int, long>>();
        internal byte[] Code;

        internal static Profile Load(string path)
        {
            var p = new Profile();
            var code = new List<byte>();
            var ended = false;
            var lines = File.ReadAllLines(path);
            if (lines.Length == 0 || lines[0].Trim() != "sbm-height-patch-profile 1")
                throw new InvalidDataException("not a height patch profile: " + path);
            foreach (var raw in lines.Skip(1))
            {
                var t = raw.Trim().Split(' ');
                switch (t[0])
                {
                    case "exe": p.Exe = t[1]; break;
                    case "sha256": p.Sha256 = t[1]; break;
                    case "data_size": p.DataSize = int.Parse(t[1]); break;
                    case "alloc_size": p.AllocSize = int.Parse(t[1]); break;
                    case "rscale_bits": p.RScaleBits = uint.Parse(t[1], NumberStyles.HexNumber); break;
                    case "render_terrain": p.RenderTerrainRva = long.Parse(t[1], NumberStyles.HexNumber); break;
                    case "field": p.Fields[t[1]] = int.Parse(t[2]); break;
                    case "site":
                        p.Sites.Add(new Site
                        {
                            Kind = t[1], Rva = long.Parse(t[2], NumberStyles.HexNumber), Length = int.Parse(t[3]),
                            Cave = int.Parse(t[4]), BackFixup = int.Parse(t[5]),
                            BackRva = long.Parse(t[6], NumberStyles.HexNumber), Original = Hex(t[7])
                        });
                        break;
                    case "redir":
                        p.Redirects.Add(new Redirect
                        {
                            Rva = long.Parse(t[1], NumberStyles.HexNumber), Length = int.Parse(t[2]),
                            DispOff = int.Parse(t[3]), Field = t[4], Original = Hex(t[5])
                        });
                        break;
                    case "img":
                        p.ImageFixups.Add(new KeyValuePair<int, long>(int.Parse(t[1]),
                            long.Parse(t[2], NumberStyles.HexNumber)));
                        break;
                    case "code": code.AddRange(Hex(t[1])); break;
                    case "end": ended = true; break;
                    default: throw new InvalidDataException("unknown profile line: " + raw);
                }
            }
            if (!ended) throw new InvalidDataException("truncated profile: " + path);
            p.Code = code.ToArray();
            if (p.DataSize + p.Code.Length != p.AllocSize)
                throw new InvalidDataException("profile size mismatch: " + path);
            return p;
        }

        internal static byte[] Hex(string s)
        {
            var b = new byte[s.Length / 2];
            for (var i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(2 * i, 2), 16);
            return b;
        }
    }

    internal static class Program
    {
        private const ulong Magic = 0x3130305048424253UL; // "SBBHP001"

        private static IntPtr process;
        private static long moduleBase;
        private static long moduleSize;
        private static Profile profile;

        private static int Main(string[] args)
        {
            try
            {
                var argv = new List<string>();
                foreach (var a in args) { if (a == "--") break; argv.Add(a); }
                int pid = 0;
                var i = argv.IndexOf("--pid");
                if (i >= 0) { pid = int.Parse(argv[i + 1]); argv.RemoveRange(i, 2); }
                var probes = new List<int[]>();
                while ((i = argv.IndexOf("--probe")) >= 0)
                {
                    var v = argv[i + 1].Split(',').Select(t => int.Parse(t, CultureInfo.InvariantCulture)).ToArray();
                    if (v.Length != 3) throw new ArgumentException("--probe takes x,y,v");
                    probes.Add(v);
                    argv.RemoveRange(i, 2);
                }
                if (argv.Count == 0) throw new ArgumentException("usage: enable W H [--probe x,y,v ...] | disable | status [--pid N] --");
                var target = pid != 0 ? Process.GetProcessById(pid) : FindGameAncestor();
                Open(target);
                switch (argv[0])
                {
                    case "enable":
                        Enable(int.Parse(argv[1]), int.Parse(argv[2]), probes);
                        break;
                    case "disable":
                        Disable();
                        break;
                    case "status":
                        break;
                    default:
                        throw new ArgumentException("unknown command " + argv[0]);
                }
                Console.WriteLine(Status());
                return 0;
            }
            catch (Exception e)
            {
                Console.WriteLine("error " + e.Message.Replace('\n', ' '));
                return 1;
            }
        }

        // ---- process selection and gating ------------------------------------------------------------

        private static Process FindGameAncestor()
        {
            var parents = new Dictionary<int, int>();
            var snap = Native.CreateToolhelp32Snapshot(Native.Th32csSnapProcess, 0);
            try
            {
                var e = new Native.ProcessEntry32 { dwSize = (uint)Marshal.SizeOf(typeof(Native.ProcessEntry32)) };
                if (Native.Process32First(snap, ref e))
                    do parents[(int)e.th32ProcessID] = (int)e.th32ParentProcessID;
                    while (Native.Process32Next(snap, ref e));
            }
            finally { Native.CloseHandle(snap); }
            var seen = new HashSet<int>();
            var cur = Process.GetCurrentProcess().Id;
            int parent;
            while (parents.TryGetValue(cur, out parent) && parent > 0 && seen.Add(parent))
            {
                try
                {
                    var p = Process.GetProcessById(parent);
                    var n = p.ProcessName.ToLowerInvariant();
                    if (n == "mars" || n == "marsdebug") return p;
                }
                catch (ArgumentException) { }
                cur = parent;
            }
            throw new InvalidOperationException("no game process among the helper's ancestors");
        }

        private static void Open(Process target)
        {
            var path = target.MainModule.FileName;
            string sha;
            using (var s = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var h = SHA256.Create())
                sha = BitConverter.ToString(h.ComputeHash(s)).Replace("-", "");
            var dir = Path.GetDirectoryName(typeof(Program).Assembly.Location);
            var file = Path.Combine(dir, "sbm_height_patch_" + sha.Substring(0, 16) + ".txt");
            if (!File.Exists(file))
                throw new InvalidOperationException("unsupported executable (no profile for " + Path.GetFileName(path) +
                                                    " " + sha.Substring(0, 16) + "); only Steam 1.2 is supported");
            profile = Profile.Load(file);
            if (!string.Equals(profile.Sha256, sha, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("profile hash mismatch");
            process = Native.OpenProcess(Native.ProcessAll, false, target.Id);
            if (process == IntPtr.Zero) throw new Win32Exception();
            moduleBase = target.MainModule.BaseAddress.ToInt64();
            moduleSize = target.MainModule.ModuleMemorySize;
            foreach (var s in profile.Sites)
                if (s.Rva <= 0 || s.BackRva <= s.Rva || s.BackRva >= moduleSize)
                    throw new InvalidDataException(string.Format("site {0:X} outside the image", s.Rva));
            foreach (var r in profile.Redirects)
                if (r.Rva <= 0 || r.Rva + r.Length >= moduleSize || !profile.Fields.ContainsKey(r.Field))
                    throw new InvalidDataException(string.Format("redirect {0:X} invalid", r.Rva));
            foreach (var f in profile.ImageFixups)
                if (f.Value <= 0 || f.Value >= moduleSize)
                    throw new InvalidDataException(string.Format("image fixup {0:X} outside the image", f.Value));
            if (profile.RenderTerrainRva < 0 || profile.RenderTerrainRva >= moduleSize)
                throw new InvalidDataException("render terrain outside the image");
        }

        // ---- memory helpers --------------------------------------------------------------------------

        private static byte[] Read(long addr, int n)
        {
            var b = new byte[n];
            UIntPtr got;
            if (!Native.ReadProcessMemory(process, new IntPtr(addr), b, new UIntPtr((uint)n), out got) ||
                got.ToUInt64() != (ulong)n)
                throw new InvalidOperationException(string.Format("read failed at {0:X}", addr));
            return b;
        }

        private static void Write(long addr, byte[] b)
        {
            var size = new UIntPtr((uint)b.Length);
            uint old;
            if (!Native.VirtualProtectEx(process, new IntPtr(addr), size, Native.PageExecuteReadWrite, out old))
                throw new InvalidOperationException(string.Format("protect failed at {0:X}", addr));
            try
            {
                UIntPtr put;
                if (!Native.WriteProcessMemory(process, new IntPtr(addr), b, size, out put) ||
                    put.ToUInt64() != (ulong)b.Length)
                    throw new InvalidOperationException(string.Format("write failed at {0:X}", addr));
                Native.FlushInstructionCache(process, new IntPtr(addr), size);
            }
            finally
            {
                uint ignored;
                Native.VirtualProtectEx(process, new IntPtr(addr), size, old, out ignored);
            }
        }

        private static void WriteData(long allocBase, string field, byte[] b)
        {
            UIntPtr put;
            if (!Native.WriteProcessMemory(process, new IntPtr(allocBase + profile.Fields[field]), b,
                    new UIntPtr((uint)b.Length), out put))
                throw new InvalidOperationException("data write failed: " + field);
        }

        // ---- install state ---------------------------------------------------------------------------

        private static byte[] JumpBytes(Site s, long allocBase)
        {
            var b = new byte[s.Length];
            var rel = allocBase + s.Cave - (moduleBase + s.Rva + 5);
            if (rel > int.MaxValue || rel < int.MinValue) throw new InvalidOperationException("cave out of jump range");
            b[0] = 0xE9;
            BitConverter.GetBytes((int)rel).CopyTo(b, 1);
            for (var i = 5; i < b.Length; i++) b[i] = 0x90;
            return b;
        }

        private static byte[] RedirectBytes(Redirect r, long allocBase)
        {
            var b = (byte[])r.Original.Clone();
            var rel = allocBase + profile.Fields[r.Field] - (moduleBase + r.Rva + r.Length);
            if (rel > int.MaxValue || rel < int.MinValue) throw new InvalidOperationException("data out of rip range");
            BitConverter.GetBytes((int)rel).CopyTo(b, r.DispOff);
            return b;
        }

        /// <summary>Allocation base of the live install, or 0 when every site holds its original bytes.</summary>
        private static long FindInstall()
        {
            long found = 0;
            int patched = 0, original = 0;
            foreach (var s in profile.Sites)
            {
                var cur = Read(moduleBase + s.Rva, s.Length);
                if (cur.SequenceEqual(s.Original)) { original++; continue; }
                if (cur[0] != 0xE9) throw new InvalidOperationException(string.Format(
                    "site {0:X} holds unexpected bytes (another patch?)", s.Rva));
                var target = moduleBase + s.Rva + 5 + BitConverter.ToInt32(cur, 1);
                var allocBase = target - s.Cave;
                if (found != 0 && found != allocBase) throw new InvalidOperationException("sites point at two installs");
                found = allocBase;
                patched++;
            }
            foreach (var r in profile.Redirects)
            {
                var cur = Read(moduleBase + r.Rva, r.Length);
                if (cur.SequenceEqual(r.Original)) { original++; continue; }
                var implied = moduleBase + r.Rva + r.Length + BitConverter.ToInt32(cur, r.DispOff) - profile.Fields[r.Field];
                if (found == 0 || implied != found || !cur.SequenceEqual(RedirectBytes(r, found)))
                    throw new InvalidOperationException(string.Format("redirect {0:X} holds unexpected bytes", r.Rva));
                patched++;
            }
            if (patched != 0 && original != 0)
                throw new InvalidOperationException(string.Format("partial install ({0} patched, {1} original)", patched, original));
            if (found != 0 && BitConverter.ToUInt64(Read(found + profile.Fields["VERSION"], 8), 0) != Magic)
                throw new InvalidOperationException("detour target is not this helper's install");
            return found;
        }

        private static long Allocate()
        {
            var size = (long)profile.AllocSize;
            var imageEnd = moduleBase + 0x10000000L; // past the image and its nearby DLLs
            for (long delta = 0; delta < 0x60000000L; delta += 0x10000)
            {
                foreach (var cand in new[] { (moduleBase + 0x2000000L + delta) & ~0xFFFFL, (moduleBase - 0x100000L - delta) & ~0xFFFFL })
                {
                    if (cand <= 0) continue;
                    var p = Native.VirtualAllocEx(process, new IntPtr(cand), new UIntPtr((ulong)size),
                        Native.MemCommit | Native.MemReserve, Native.PageExecuteReadWrite);
                    if (p != IntPtr.Zero) return p.ToInt64();
                }
            }
            GC.KeepAlive(imageEnd);
            throw new InvalidOperationException("no free memory within jump range of the game image");
        }

        private static void Enable(int w, int h, List<int[]> probes)
        {
            if (w <= 0 || h <= 0 || (long)w * h * 2 > int.MaxValue) throw new ArgumentException("bad terrain size");
            // The patch is bound to one terrain object: the rendered map's, which the caller (the mod)
            // guarantees is the expanded surface. Other maps of the same size (an expanded underground)
            // are never patched.
            if (profile.RenderTerrainRva == 0) throw new InvalidOperationException("profile has no render terrain");
            var terrain = BitConverter.ToInt64(Read(moduleBase + profile.RenderTerrainRva, 8), 0);
            if (terrain == 0) throw new InvalidOperationException("no rendered map");
            var td = Read(terrain, 0x98);
            if (BitConverter.ToInt32(td, 0x28) != w || BitConverter.ToInt32(td, 0x2C) != h)
                throw new InvalidOperationException(string.Format("the rendered map is {0}x{1}, not {2}x{3}",
                    BitConverter.ToInt32(td, 0x28), BitConverter.ToInt32(td, 0x2C), w, h));
            // Maps of the same size are told apart by their heights: the caller reads them through the game
            // while the patch is not bound to this terrain, so they are the raw stored values.
            var heights = BitConverter.ToInt64(td, 0x90);
            if (heights == 0) throw new InvalidOperationException("the rendered map has no height buffer");
            foreach (var p in probes)
            {
                if (p[0] < 0 || p[1] < 0 || p[0] >= w || p[1] >= h) throw new ArgumentException("probe outside the map");
                var have = BitConverter.ToUInt16(Read(heights + 2L * ((long)p[1] * w + p[0]), 2), 0);
                if (have != p[2])
                    throw new InvalidOperationException(string.Format(
                        "the rendered map is not the requested one (height {0} at {1},{2}, expected {3})", have, p[0], p[1], p[2]));
            }
            var allocBase = FindInstall();
            if (allocBase == 0)
            {
                allocBase = Allocate();
                var data = new byte[profile.DataSize];
                BitConverter.GetBytes(0x3C23D70Au).CopyTo(data, profile.Fields["RENDER"]);
                BitConverter.GetBytes(profile.RScaleBits).CopyTo(data, profile.Fields["RSCALE"]);
                BitConverter.GetBytes(Magic).CopyTo(data, profile.Fields["VERSION"]);
                var code = (byte[])profile.Code.Clone();
                foreach (var s in profile.Sites)
                    BitConverter.GetBytes(moduleBase + s.BackRva).CopyTo(code, s.BackFixup - profile.DataSize);
                foreach (var f in profile.ImageFixups)
                    BitConverter.GetBytes(moduleBase + f.Value).CopyTo(code, f.Key - profile.DataSize);
                Write(allocBase, data.Concat(code).ToArray());
                Register(allocBase, terrain, w, h);
                PatchSites(allocBase, true);
            }
            else
            {
                Register(allocBase, terrain, w, h);
            }
        }

        private static void Disable()
        {
            var allocBase = FindInstall();
            if (allocBase == 0) return;
            Register(allocBase, 0, 0, 0);
            PatchSites(allocBase, false);
            // The allocation stays: a thread may still be inside a cave; it returns to original code.
        }

        private static void Register(long allocBase, long terrain, int w, int h)
        {
            // Unregister first (TERRAIN 0 matches no terrain; the caves then pass raw values through),
            // clear the ranges, write size and ranges, and register the terrain last.
            WriteData(allocBase, "TERRAIN", BitConverter.GetBytes(0L));
            WriteData(allocBase, "W", BitConverter.GetBytes(0));
            WriteData(allocBase, "H", BitConverter.GetBytes(0));
            foreach (var f in new[] { "LO", "HI", "LO2", "HI2" }) WriteData(allocBase, f, BitConverter.GetBytes(0L));
            if (terrain == 0) return;
            long size = (long)w * h * 2;
            WriteData(allocBase, "SIZE", BitConverter.GetBytes(size));
            var td = Read(terrain, 0x98);
            long heights = BitConverter.ToInt64(td, 0x90);
            if (heights == 0) throw new InvalidOperationException("terrain has no height buffer");
            long overlay = td[8] != 0 ? BitConverter.ToInt64(td, 0) : 0;
            WriteData(allocBase, "LO2", BitConverter.GetBytes(overlay));
            WriteData(allocBase, "HI2", BitConverter.GetBytes(overlay != 0 ? overlay + size : 0L));
            WriteData(allocBase, "LO", BitConverter.GetBytes(heights));
            WriteData(allocBase, "HI", BitConverter.GetBytes(heights + size));
            WriteData(allocBase, "H", BitConverter.GetBytes(h));
            WriteData(allocBase, "W", BitConverter.GetBytes(w));
            WriteData(allocBase, "TERRAIN", BitConverter.GetBytes(terrain));
        }

        // ---- patching with every thread stopped outside the patched bytes ----------------------------

        private static void PatchSites(long allocBase, bool install)
        {
            for (var attempt = 0; attempt < 50; attempt++)
            {
                var threads = SuspendAll();
                try
                {
                    if (threads.Any(t => InsideSite(Rip(t))))
                        continue; // resume in finally, retry
                    foreach (var s in profile.Sites)
                        Write(moduleBase + s.Rva, install ? JumpBytes(s, allocBase) : s.Original);
                    foreach (var r in profile.Redirects)
                        Write(moduleBase + r.Rva, install ? RedirectBytes(r, allocBase) : r.Original);
                    return;
                }
                finally
                {
                    foreach (var t in threads) { Native.ResumeThread(t); Native.CloseHandle(t); }
                    if (attempt < 49) Thread.Sleep(2);
                }
            }
            throw new InvalidOperationException("a game thread kept executing inside a patch site");
        }

        private static bool InsideSite(long rip)
        {
            foreach (var r in profile.Redirects)
            {
                var a = moduleBase + r.Rva;
                if (rip > a && rip < a + r.Length) return true;
            }
            foreach (var s in profile.Sites)
            {
                var a = moduleBase + s.Rva;
                if (rip > a && rip < a + s.Length) return true;
            }
            return false;
        }

        private static List<IntPtr> SuspendAll()
        {
            var pid = (uint)GetProcessId(process);
            var list = new List<IntPtr>();
            var snap = Native.CreateToolhelp32Snapshot(Native.Th32csSnapThread, 0);
            try
            {
                var e = new Native.ThreadEntry32 { dwSize = (uint)Marshal.SizeOf(typeof(Native.ThreadEntry32)) };
                if (Native.Thread32First(snap, ref e))
                    do
                    {
                        if (e.th32OwnerProcessID != pid) continue;
                        var t = Native.OpenThread(Native.ThreadSuspendResume | Native.ThreadGetContext | Native.ThreadQuery,
                            false, e.th32ThreadID);
                        if (t == IntPtr.Zero) continue;
                        if (Native.SuspendThread(t) == 0xFFFFFFFF) { Native.CloseHandle(t); continue; }
                        list.Add(t);
                    } while (Native.Thread32Next(snap, ref e));
            }
            finally { Native.CloseHandle(snap); }
            return list;
        }

        [DllImport("kernel32.dll")]
        private static extern int GetProcessId(IntPtr process);

        private static long Rip(IntPtr thread)
        {
            // x64 CONTEXT: 0x4D0 bytes, 16-byte aligned; ContextFlags at 0x30, Rip at 0xF8.
            var raw = Marshal.AllocHGlobal(0x4D0 + 16);
            try
            {
                var ctx = new IntPtr((raw.ToInt64() + 15) & ~15L);
                for (var i = 0; i < 0x4D0; i += 8) Marshal.WriteInt64(ctx, i, 0);
                Marshal.WriteInt32(ctx, 0x30, 0x100001); // CONTEXT_AMD64 | CONTEXT_CONTROL
                if (!Native.GetThreadContext(thread, ctx)) return 0;
                return Marshal.ReadInt64(ctx, 0xF8);
            }
            finally { Marshal.FreeHGlobal(raw); }
        }

        // ---- status ----------------------------------------------------------------------------------

        private static string Status()
        {
            var allocBase = FindInstall();
            var s = string.Format("ok installed={0} exe={1}", allocBase != 0 ? 1 : 0, profile.Exe);
            if (allocBase != 0)
            {
                var d = Read(allocBase, profile.DataSize);
                s += string.Format(" base={0:X} terrain={7:X} w={1} h={2} lo={3:X} hi={4:X} lo2={5:X} render={6}",
                    allocBase, BitConverter.ToInt32(d, profile.Fields["W"]), BitConverter.ToInt32(d, profile.Fields["H"]),
                    BitConverter.ToInt64(d, profile.Fields["LO"]), BitConverter.ToInt64(d, profile.Fields["HI"]),
                    BitConverter.ToInt64(d, profile.Fields["LO2"]),
                    BitConverter.ToSingle(d, profile.Fields["RENDER"]).ToString("R", CultureInfo.InvariantCulture),
                    BitConverter.ToInt64(d, profile.Fields["TERRAIN"]));
            }
            if (profile.RenderTerrainRva != 0)
            {
                var t = BitConverter.ToInt64(Read(moduleBase + profile.RenderTerrainRva, 8), 0);
                if (t != 0)
                {
                    var td = Read(t, 0x98);
                    var tx = Read(t + 0xC0, 8);
                    s += string.Format(" render_terrain={0:X} rw={1} rh={2} rheights={3:X} rxor={4:X} roverlay={5}", t,
                        BitConverter.ToInt32(td, 0x28), BitConverter.ToInt32(td, 0x2C), BitConverter.ToInt64(td, 0x90),
                        BitConverter.ToInt64(tx, 0), td[8]);
                }
                else s += " render_terrain=0";
            }
            return s;
        }
    }
}
