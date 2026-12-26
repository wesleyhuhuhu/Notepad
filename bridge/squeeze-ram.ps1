# Asks Windows to take back RAM that other apps hold but aren't using, as it does by itself when a
# game needs room. Nothing is closed: the memory moves to Windows' compressed store or the page
# file, and comes back when the app touches it.
#   1. Trim: every app of this user gives up the RAM it isn't using right now.
#   2. Claim: Windows is in no hurry to write that out (about 0.15 GB/s), so claim -NeedGB of RAM
#      for some seconds, which makes it write at SSD speed, then give it all back. Skipped while
#      CS2 runs, because the PC is short of RAM meanwhile.
# basalt.js runs this before it loads a model listed in "freeRamGB" when too little RAM is free.
# Trim leaves alone: the app in front, games and Steam, the bridge and the models.
# Prints: apps trimmed, GB claimed, seconds.
param(
  [double]$NeedGB = 0,
  [int]$MaxSeconds = 25,
  [string]$Skip = 'basalt,llama-server,node,python,powershell,cs2,steam,steamservice,steamwebhelper',
  [string]$AlsoSkip = '' # the games in config.json
)
$ErrorActionPreference = 'SilentlyContinue'
Add-Type -TypeDefinition @"
using System; using System.Collections.Generic; using System.Diagnostics; using System.Runtime.InteropServices; using System.Threading;
public static class Squeeze {
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
  [DllImport("kernel32.dll")] static extern IntPtr VirtualAlloc(IntPtr at, UIntPtr size, uint type, uint protect);
  [DllImport("kernel32.dll")] static extern bool VirtualFree(IntPtr at, UIntPtr size, uint type);
  [StructLayout(LayoutKind.Sequential)] struct Mem { public uint Length, Load; public ulong TotalPhys, AvailPhys, TotalCommit, AvailCommit, TotalVirtual, AvailVirtual, AvailExtended; }
  [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref Mem m);
  static Mem Now() { Mem m = new Mem(); m.Length = (uint)Marshal.SizeOf(typeof(Mem)); GlobalMemoryStatusEx(ref m); return m; }
  const ulong GB = 1UL << 30, Chunk = 128UL << 20;

  public static int Trim(string[] skip) {
    uint front; GetWindowThreadProcessId(GetForegroundWindow(), out front);
    int session = Process.GetCurrentProcess().SessionId, n = 0;
    foreach (Process p in Process.GetProcesses()) {
      if (p.SessionId != session || p.Id == front || Array.IndexOf(skip, p.ProcessName.ToLowerInvariant()) >= 0) continue;
      IntPtr h = OpenProcess(0x1100, false, p.Id); // set quota, query limited information
      if (h == IntPtr.Zero) continue;
      if (EmptyWorkingSet(h)) n++;
      CloseHandle(h);
    }
    return n;
  }

  // Touches needGB of RAM, pausing while under 0.75 GB is free, then frees it.
  public static double Claim(double needGB, int maxSeconds) {
    ulong want = (ulong)(needGB * GB);
    Mem m = Now();
    if (m.AvailPhys >= want || m.AvailCommit < want + 4 * GB) return 0; // enough already, or not enough commit left
    int chunks = (int)(want / Chunk), next = -1; long done = 0;
    IntPtr[] held = new IntPtr[chunks];
    Stopwatch clock = Stopwatch.StartNew();
    List<Thread> threads = new List<Thread>();
    for (int t = 0; t < 6; t++) {
      Thread th = new Thread(delegate() {
        int i;
        while ((i = Interlocked.Increment(ref next)) < chunks) {
          while (Now().AvailPhys < GB * 3 / 4 && clock.Elapsed.TotalSeconds < maxSeconds) Thread.Sleep(20);
          if (clock.Elapsed.TotalSeconds >= maxSeconds) return;
          held[i] = VirtualAlloc(IntPtr.Zero, (UIntPtr)Chunk, 0x3000, 4);
          if (held[i] == IntPtr.Zero) return;
          for (long o = 0; o < (long)Chunk; o += 4096) Marshal.WriteByte(new IntPtr(held[i].ToInt64() + o), 1);
          Interlocked.Increment(ref done);
        }
      });
      th.Start(); threads.Add(th);
    }
    foreach (Thread th in threads) th.Join();
    foreach (IntPtr p in held) if (p != IntPtr.Zero) VirtualFree(p, UIntPtr.Zero, 0x8000);
    return (double)done * Chunk / GB;
  }
}
"@
$clock = [Diagnostics.Stopwatch]::StartNew()
$apps = [Squeeze]::Trim(("$Skip,$AlsoSkip".ToLowerInvariant() -split ',' -ne ''))
$game = Get-Process cs2 # the claim leaves almost no free RAM for some seconds: not during a match
$claimed = if ($NeedGB -gt 0 -and -not $game) { [Squeeze]::Claim($NeedGB, $MaxSeconds) } else { 0 }
[string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} {1:0.0} {2:0.0}', $apps, $claimed, $clock.Elapsed.TotalSeconds)
