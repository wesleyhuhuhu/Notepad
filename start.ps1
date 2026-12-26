<#
  Starts everything needed to use your local model from the website:
    1. Tailscale Funnel -> public HTTPS URL that forwards to the bridge
    2. The bridge (runs in this window; Ctrl+C to stop). It starts Basalt and loads "model" from
       bridge\config.json.

  Usage:
    .\start.ps1
    .\start.ps1 -NoFunnel             # local only, no internet access
    .\start.ps1 -KeepRunning -Quiet   # what the login task uses (autostart.ps1): restart the
                                      # bridge if it stops, and don't print the access token
#>
param(
  [switch]$NoFunnel,
  [switch]$KeepRunning,
  [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$bridge = Join-Path $root 'bridge'
$configPath = Join-Path $bridge 'config.json'

function Info($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

# Read config (server.js creates it with a token on first run; do the same here so we can print the link)
if (-not (Test-Path $configPath)) {
  Copy-Item (Join-Path $bridge 'config.example.json') $configPath
}
$cfg = Get-Content $configPath -Raw | ConvertFrom-Json
if (-not $cfg.accessToken) {
  $bytes = New-Object byte[] 24
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $token = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
  $cfg | Add-Member -NotePropertyName accessToken -NotePropertyValue $token -Force
  $cfg | ConvertTo-Json -Depth 5 | Set-Content $configPath -Encoding utf8
  Info "Generated a new access token in bridge\config.json"
}
$port = if ($cfg.port) { [int]$cfg.port } else { 8787 }
# tailscale prints normal messages on stderr, which Windows PowerShell treats as errors.
# From here on, show their output as plain text instead of stopping the script.
$ErrorActionPreference = 'Continue'
function Show { process { Write-Host "$_" } }

# 1. Public URL via Tailscale Funnel
if (-not $NoFunnel) {
  Info "Exposing bridge port $port with Tailscale Funnel"
  & tailscale funnel --bg $port 2>&1 | Show
  $dns = ((& tailscale status --json) | ConvertFrom-Json).Self.DNSName.TrimEnd('.')
  $publicUrl = "https://$dns"
  Write-Host ""
  Write-Host "Public bridge URL: $publicUrl" -ForegroundColor Green
  if (-not $Quiet) { Write-Host "Access token:      $($cfg.accessToken)" -ForegroundColor Green }
  if ($cfg.siteUrl -and -not $Quiet) {
    Write-Host "One-click link:    $($cfg.siteUrl)#bridge=$([uri]::EscapeDataString($publicUrl))&token=$([uri]::EscapeDataString($cfg.accessToken))" -ForegroundColor Green
  }
  Write-Host "(Stop public access later with: tailscale funnel --https=443 off)"
  Write-Host ""
}

# 2. Bridge (foreground)
Info "Starting bridge (Ctrl+C to stop)"
if (-not $KeepRunning) {
  & node (Join-Path $bridge 'server.js')
  exit $LASTEXITCODE
}
# Started at login: if the bridge ever stops, start it again.
$ErrorActionPreference = 'Continue'
while ($true) {
  & node (Join-Path $bridge 'server.js')
  Info "Bridge stopped (exit code $LASTEXITCODE). Restarting in 10 seconds"
  Start-Sleep -Seconds 10
}
