# Runs beside the bridge (sleep.js) and does what Node can't: knows when the keyboard or mouse was
# used last and whether another program keeps the PC awake, keeps it awake itself, and puts it to sleep.
# One command per line on stdin, one line of JSON back:
#   state    { input: seconds since the last key or mouse move, others: another program wants the PC awake }
#   hold     keeps the PC awake until "release", or until this program ends (it does with the bridge)
#   release
#   sleep    { slept: true } once the PC is awake again, { error } if Windows refused
#   pico ..  passes a line to the Pico that wakes this PC (wake/main.py) over its USB port, and its answer back
# No admin rights needed, and no Windows setting is changed.
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class Power {
  [DllImport("powrprof.dll")] static extern uint CallNtPowerInformation(int level, IntPtr input, uint inputSize, out uint state, uint size);
  [DllImport("powrprof.dll", SetLastError = true)] static extern bool SetSuspendState(bool hibernate, bool force, bool noWake);
  [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
  [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput i);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long id);
  [StructLayout(LayoutKind.Sequential, Pack = 4)] struct Privileges { public int Count; public long Id; public int Attributes; }
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref Privileges p, int size, IntPtr before, IntPtr beforeSize);
  const uint Continuous = 0x80000000, System_ = 1;

  public static uint Idle() { var i = new LastInput(); i.Size = 8; GetLastInputInfo(ref i); return unchecked((uint)Environment.TickCount - i.Time) / 1000; }
  public static void Hold(bool on) { SetThreadExecutionState(on ? Continuous | System_ : Continuous); }
  // Whether anything wants the PC awake. Our own hold counts too, so it is let go before asking.
  public static bool Wanted() { uint s; return CallNtPowerInformation(16, IntPtr.Zero, 0, out s, 4) == 0 && (s & System_) != 0; }
  // Sleeping needs this right switched on. Every user of the PC has it.
  public static bool Allow() {
    IntPtr token; var p = new Privileges(); p.Count = 1; p.Attributes = 2;
    if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return false;
    try { return LookupPrivilegeValue(null, "SeShutdownPrivilege", out p.Id) && AdjustTokenPrivileges(token, false, ref p, 0, IntPtr.Zero, IntPtr.Zero) && Marshal.GetLastWin32Error() == 0; }
    finally { CloseHandle(token); }
  }
  // Returns when the PC is awake again. Wake-ups from the network stay allowed.
  public static int Sleep() { return SetSuspendState(false, false, false) ? 0 : Math.Max(1, Marshal.GetLastWin32Error()); }
}
"@
function Send-Pico($line) {
  $there = [IO.Ports.SerialPort]::GetPortNames()
  $name = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB' -ErrorAction SilentlyContinue | Where-Object PSChildName -like 'VID_2E8A*' | Get-ChildItem -ErrorAction SilentlyContinue |
    ForEach-Object { (Get-ItemProperty "$($_.PSPath)\Device Parameters" -ErrorAction SilentlyContinue).PortName } | Where-Object { $_ -in $there } | Select-Object -First 1
  if (-not $name) { return '{"error":"it is not plugged in"}' }
  $p = New-Object IO.Ports.SerialPort $name, 115200
  $p.DtrEnable = $true; $p.ReadTimeout = 16000; $p.WriteTimeout = 3000; $p.NewLine = "`n"
  try {
    $p.Open(); $p.DiscardInBuffer(); $p.WriteLine($line)
    for ($i = 0; $i -lt 20; $i++) { $l = $p.ReadLine().Trim(); if ($l -like '{*"wake":*}*') { return $l } }
    '{"error":"it says something else"}'
  } catch [UnauthorizedAccessException] { '{"error":"another program uses it"}' } catch { '{"error":"no answer"}' } finally { $p.Dispose() }
}
$held = $false
$able = [Power]::Allow()
while ($null -ne ($line = [Console]::In.ReadLine())) {
  if ($line.StartsWith('pico ')) { [Console]::Out.WriteLine((Send-Pico $line.Substring(5))); continue }
  switch ($line.Trim()) {
    'state' {
      if ($held) { [Power]::Hold($false) }
      $others = [Power]::Wanted()
      if ($held) { [Power]::Hold($true) }
      $out = @{ input = [Power]::Idle(); others = $others; able = $able }
    }
    'hold' { [Power]::Hold($true); $held = $true; $out = @{ held = $true } }
    'release' { [Power]::Hold($false); $held = $false; $out = @{ held = $false } }
    'sleep' {
      [Power]::Hold($false); $held = $false
      $code = [Power]::Sleep()
      $out = if ($code) { @{ error = "Windows didn't go to sleep (error $code)" } } else { @{ slept = $true } }
    }
    default { $out = @{ error = 'unknown command' } }
  }
  [Console]::Out.WriteLine((ConvertTo-Json $out -Compress))
}
