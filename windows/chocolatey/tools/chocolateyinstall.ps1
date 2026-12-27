$ErrorActionPreference = 'Stop'

if ([Environment]::OSVersion.Version -lt [version]'10.0.22000') {
  throw 'Readme needs Windows 11 (build 22000 or later).'
}

# Readme updates itself, so it can already be ahead of this package. Don't take it back.
$uninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{C36E7616-CE4A-441A-9261-70C86AF100BA}_is1'
$installed = Get-ItemProperty "HKCU:\$uninstallKey", "HKLM:\$uninstallKey" -ErrorAction SilentlyContinue |
  Where-Object { [version]$_.DisplayVersion -gt [version]'{{version}}' } | Select-Object -First 1
if ($installed) {
  Write-Host "Readme $($installed.DisplayVersion) is already installed, which is newer than this package. Leaving it as it is."
  return
}

# The machine's own architecture: this process may be an x64 one running on an ARM64 PC.
$machine = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
if ($machine.PROCESSOR_ARCHITECTURE -eq 'ARM64') {
  $url = 'https://github.com/rajanchavda/readme/releases/download/v{{version}}/Readme-Setup-{{version}}-arm64.exe'
  $checksum = '{{sha256-arm64}}'
} else {
  $url = 'https://github.com/rajanchavda/readme/releases/download/v{{version}}/Readme-Setup-{{version}}-x64.exe'
  $checksum = '{{sha256-x64}}'
}

$packageArgs = @{
  packageName    = $env:ChocolateyPackageName
  fileType       = 'exe'
  url64bit       = $url
  checksum64     = $checksum
  checksumType64 = 'sha256'
  silentArgs     = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'
  validExitCodes = @(0)
}
Install-ChocolateyPackage @packageArgs
