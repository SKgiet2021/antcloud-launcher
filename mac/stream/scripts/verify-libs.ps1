$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $root 'libs\windows\LIBS-PIN.json'
if (-not (Test-Path $manifestPath)) { throw "Missing $manifestPath" }
$manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
$bad = @()
foreach ($entry in $manifest.files) {
    $path = Join-Path $root ('libs\windows\' + ($entry.path -replace '/', '\'))
    if (-not (Test-Path $path)) { $bad += "missing $($entry.path)"; continue }
    $size = (Get-Item $path).Length
    if ($size -ne $entry.size) { $bad += "size $($entry.path)"; continue }
    $hash = (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $entry.sha256) { $bad += "hash $($entry.path)" }
}
if ($bad.Count -gt 0) { $bad | ForEach-Object { Write-Error $_ }; exit 1 }
Write-Output ("Verified " + $manifest.files.Count + " pinned prebuilt files.")
