<#
  Sets up the Raspberry Pi Pico W or Pico 2 W that wakes this PC (main.py). Run it once:

    powershell -ExecutionPolicy Bypass -File wake\setup.ps1

  It puts MicroPython on the Pico (fetched from micropython.org), copies main.py there, and asks for
  your Wi-Fi name and password. Those go to the Pico over the USB cable and nowhere else.
  Run it again after changing the Wi-Fi password: it skips what is done already.
#>
param([switch]$Reinstall)
$ErrorActionPreference = 'Stop'
$version = '20260824-v1.29.0'
function Say($t, $c = 'Cyan') { Write-Host "==> $t" -ForegroundColor $c }

function Find-Port {
  $there = [IO.Ports.SerialPort]::GetPortNames()
  Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB' -ErrorAction SilentlyContinue | Where-Object PSChildName -like 'VID_2E8A*' | Get-ChildItem -ErrorAction SilentlyContinue |
    ForEach-Object { (Get-ItemProperty "$($_.PSPath)\Device Parameters" -ErrorAction SilentlyContinue).PortName } | Where-Object { $_ -in $there } | Select-Object -First 1
}
function Find-Drive { Get-CimInstance Win32_LogicalDisk | Where-Object { $_.VolumeName -in 'RP2350', 'RPI-RP2' } | Select-Object -First 1 }
function Wait-For($what, $seconds) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) { $x = & $what; if ($x) { return $x }; Start-Sleep -Milliseconds 500 }
}
function Open-Port {
  # The bridge looks in once a minute, so the port may be taken for a moment.
  for ($i = 0; $i -lt 40; $i++) {
    $name = Find-Port
    if ($name) {
      try { $p = New-Object IO.Ports.SerialPort $name, 115200; $p.DtrEnable = $true; $p.ReadTimeout = 20000; $p.WriteTimeout = 5000; $p.NewLine = "`n"; $p.Encoding = New-Object Text.UTF8Encoding $false; $p.Open(); return $p } catch { }
    }
    Start-Sleep -Milliseconds 500
  }
  throw "The Pico's USB port can't be opened. Unplug it, plug it in again and run this once more."
}
function Ask-Pico($body) {
  $p = Open-Port
  try {
    $p.DiscardInBuffer()
    $p.WriteLine((ConvertTo-Json $body -Compress))
    for ($i = 0; $i -lt 50; $i++) { $l = $p.ReadLine(); if ($l -like '{*"wake":*}*') { return $l | ConvertFrom-Json } }
  } finally { $p.Close() }
}
# Runs Python on the Pico and returns what it printed.
function Invoke-Pico($p, $code) {
  $p.Write($code); $p.Write([string][char]4)
  $out = ''; $end = (Get-Date).AddSeconds(20)
  while (([regex]::Matches($out, [string][char]4)).Count -lt 2) { if ((Get-Date) -gt $end) { throw "The Pico doesn't answer." }; $out += $p.ReadExisting(); Start-Sleep -Milliseconds 20 }
  $parts = $out.Substring($out.IndexOf('OK') + 2).Split([char]4)
  if ($parts[1].Trim()) { throw "The Pico reported: $($parts[1])" }
  $parts[0]
}

$port = Find-Port
if (-not $port -or $Reinstall) {
  Say 'Unplug the Pico. Hold down its white BOOTSEL button, plug it into this PC, then let go.' Yellow
  $drive = Wait-For { Find-Drive } 300
  if (-not $drive) { throw 'No Pico showed up. Is it a data cable, and was the button held while plugging it in?' }
  $board = if ($drive.VolumeName -eq 'RP2350') { 'RPI_PICO2_W' } else { 'RPI_PICO_W' }
  $url = "https://micropython.org/resources/firmware/$board-$version.uf2"
  $file = Join-Path $env:TEMP "$board-$version.uf2"
  Say "Fetching MicroPython (about 1.8 MB) from $url"
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest $url -OutFile $file -UseBasicParsing
  $head = [IO.File]::ReadAllBytes($file)
  if ($head.Length -lt 500000 -or [BitConverter]::ToUInt32($head, 0) -ne 0x0A324655) { throw 'That download is not a Pico program.' }
  Say 'Putting it on the Pico'
  try { Copy-Item $file "$($drive.DeviceID)\" } catch { }  # it restarts as soon as it has everything, and the drive is gone
  if (-not (Wait-For { Find-Port } 60)) { throw "The Pico didn't start. Try again from the beginning." }
  Start-Sleep 2
}

Say 'Copying the wake-up program'
$p = Open-Port
try {
  $ready = $false
  for ($i = 0; $i -lt 8 -and -not $ready; $i++) {
    $p.Write([string][char]3 + [char]3); Start-Sleep -Milliseconds 700   # stop what runs
    $p.Write("`r" + [char]1); Start-Sleep -Milliseconds 500; $ready = $p.ReadExisting() -like '*raw REPL*'
  }
  if (-not $ready) { throw "The Pico doesn't answer. Unplug it, plug it in again and run this once more." }
  $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'main.py')))
  $null = Invoke-Pico $p "import binascii`nf=open('new.py','wb')"
  for ($i = 0; $i -lt $b64.Length; $i += 1024) { $null = Invoke-Pico $p "f.write(binascii.a2b_base64('$($b64.Substring($i, [Math]::Min(1024, $b64.Length - $i)))'))" }
  $size = (Invoke-Pico $p "f.close()`nimport os`nprint(os.stat('new.py')[6])").Trim()
  if ([int]$size -ne (Get-Item (Join-Path $PSScriptRoot 'main.py')).Length) { throw 'The copy is not complete. Run this again.' }
  $null = Invoke-Pico $p "try:`n os.remove('main.py')`nexcept OSError: pass`nos.rename('new.py','main.py')"
  $p.Write("import machine`nmachine.reset()" + [char]4)
} finally { try { $p.Close() } catch { } }
Start-Sleep 5

$now = Ask-Pico @{ say = 'look' }
if (-not $now.wifi -or (Read-Host 'It is on your Wi-Fi already. Enter another Wi-Fi name and password? (y/N)') -eq 'y') {
  $ssid = Read-Host 'Wi-Fi name (the 2.4 GHz one)'
  $secret = Read-Host 'Wi-Fi password' -AsSecureString
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret))
  $null = Ask-Pico @{ say = 'wifi'; ssid = $ssid; password = $plain }
  $plain = $null
}
Say 'Waiting for the Wi-Fi and the keyboard part (up to 2 minutes)'
$ok = $false
for ($i = 0; $i -lt 30; $i++) {
  Start-Sleep 4
  try { $now = Ask-Pico @{ say = 'look' } } catch { continue }  # it starts again once meanwhile
  if ($now.wifi -and $now.key) { $ok = $true; break }
}
if ($ok) { Say 'Done. The Pico is on your Wi-Fi and works as a wake-up key. Leave it plugged in.' Green }
elseif ($now.wifi) { Say "It's on your Wi-Fi, but couldn't fetch the keyboard part. Run this again later; until then it wakes the PC over the network only." Yellow }
else { Say "It can't get on your Wi-Fi. Check the name and password, and that it's the 2.4 GHz network, then run this again." Red }
