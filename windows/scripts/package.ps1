[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$RuntimeZip,
    [string]$Checksums
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifest = Get-Content (Join-Path $root 'package.json') -Raw | ConvertFrom-Json
$electron = $manifest.devDependencies.electron
if ($electron -notmatch '^\d+\.\d+\.\d+$') { throw 'Electron must be pinned to an exact release.' }
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root ('dist\TaoScreen-' + $manifest.version + '-win-x64') }
$OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path $OutputDirectory) { throw "Output already exists: $OutputDirectory" }

$work = Join-Path ([System.IO.Path]::GetTempPath()) ('taoscreen-package-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $base = "https://github.com/electron/electron/releases/download/v$electron"
    $asset = "electron-v$electron-win32-x64.zip"
    if (-not $Checksums) {
        $Checksums = Join-Path $work 'SHASUMS256.txt'
        Invoke-WebRequest -UseBasicParsing -Uri "$base/SHASUMS256.txt" -OutFile $Checksums
    }
    if (-not $RuntimeZip) {
        $RuntimeZip = Join-Path $work $asset
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$asset" -OutFile $RuntimeZip
    }
    $assetName = [Regex]::Escape($asset)
    $entries = @(Get-Content -LiteralPath $Checksums | Where-Object { $_ -match "^[a-f0-9]{64}\s+\*?$assetName`$" })
    if ($entries.Count -ne 1) { throw 'The official SHA-256 entry for Electron was not found.' }
    $expected = ($entries[0] -split '\s+')[0]
    if ((Get-FileHash -LiteralPath $RuntimeZip -Algorithm SHA256).Hash -ne $expected) { throw 'The Electron runtime failed SHA-256 verification.' }

    $runtime = Join-Path $work 'runtime'
    Expand-Archive -LiteralPath $RuntimeZip -DestinationPath $runtime
    $app = Join-Path $runtime 'resources\app'
    New-Item -ItemType Directory -Path $app | Out-Null
    foreach ($name in @('package.json', 'src', 'native')) {
        Copy-Item -LiteralPath (Join-Path $root $name) -Destination $app -Recurse
    }
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $root) 'LICENSE') -Destination (Join-Path $runtime 'LICENSE-TaoScreen.txt')
    Rename-Item -LiteralPath (Join-Path $runtime 'electron.exe') -NewName 'TaoScreen.exe'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputDirectory) | Out-Null
    Move-Item -LiteralPath $runtime -Destination $OutputDirectory
    Write-Output (Join-Path $OutputDirectory 'TaoScreen.exe')
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
