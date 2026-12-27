<#
.SYNOPSIS
Packs the Chocolatey package for a Readme release into windows/dist.

.DESCRIPTION
The package holds no installer: it downloads the GitHub release's, so the release must exist first.
Fills the version and the installers' SHA-256s (from the release's .sha256 files) into a copy of
windows/chocolatey, and runs choco pack on it. .github/workflows/chocolatey.yml runs this, tries
the package and submits it.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File scripts\windows-chocolatey.ps1 -Version 1.11
#>
param([Parameter(Mandatory)][ValidatePattern('^\d+(\.\d+){1,2}$')][string]$Version)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'windows\dist'
$stage = Join-Path $dist 'chocolatey'

$values = @{ '{{version}}' = $Version }
foreach ($arch in 'x64', 'arm64') {
    $url = "https://github.com/rajanchavda/readme/releases/download/v$Version/Readme-Setup-$Version-$arch.exe.sha256"
    $file = Join-Path ([IO.Path]::GetTempPath()) "readme-$arch.sha256"
    Invoke-WebRequest $url -OutFile $file -UseBasicParsing
    $hash = ((Get-Content $file -Raw).Trim() -split '\s+')[0]
    if ($hash -notmatch '^[0-9a-f]{64}$') { throw "$url doesn't start with a SHA-256" }
    $values["{{sha256-$arch}}"] = $hash
}

Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $dist | Out-Null
Copy-Item -Recurse (Join-Path $root 'windows\chocolatey') $stage
foreach ($file in Get-ChildItem $stage -Recurse -File) {
    $text = [IO.File]::ReadAllText($file.FullName)
    foreach ($key in $values.Keys) { $text = $text.Replace($key, $values[$key]) }
    if ($text.Contains('{{')) { throw "$($file.Name) still has a placeholder" }
    [IO.File]::WriteAllText($file.FullName, $text)
}

Remove-Item (Join-Path $dist 'readme.*.nupkg') -ErrorAction SilentlyContinue
& choco pack (Join-Path $stage 'readme.nuspec') --output-directory $dist
if ($LASTEXITCODE -ne 0) { throw "choco pack failed with exit code $LASTEXITCODE" }
