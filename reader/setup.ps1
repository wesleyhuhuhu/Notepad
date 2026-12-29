# Sets up the document reader (reader.js): a Python environment of its own next to this file, with
# MarkItDown and exactly the versions in requirements.txt. Needs Python 3.10 or newer; about 90 MB to
# download, 320 MB on disk. Run it again after requirements.txt changed.
$ErrorActionPreference = 'Stop'
$venv = Join-Path $PSScriptRoot '.venv'
$python = Join-Path $venv 'Scripts\python.exe'
if (-not (Test-Path $python)) {
    & python -m venv $venv
    if ($LASTEXITCODE) { throw 'Python 3.10 or newer is needed (python.org).' }
}
& $python -m pip install --disable-pip-version-check --only-binary ':all:' -r (Join-Path $PSScriptRoot 'requirements.txt')
if ($LASTEXITCODE) { throw 'Installing the packages failed.' }
Write-Host 'The document reader is ready. Restart the bridge to use it.'
