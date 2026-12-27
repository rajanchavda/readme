$ErrorActionPreference = 'Stop'

# By its Inno Setup AppId, since other apps could be called Readme. The library in Documents stays.
$uninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{C36E7616-CE4A-441A-9261-70C86AF100BA}_is1'
$installed = Get-ItemProperty "HKCU:\$uninstallKey", "HKLM:\$uninstallKey" -ErrorAction SilentlyContinue |
  Select-Object -First 1
if (-not $installed) {
  Write-Warning 'Readme is already uninstalled.'
  return
}

$packageArgs = @{
  packageName    = $env:ChocolateyPackageName
  fileType       = 'exe'
  file           = $installed.UninstallString.Trim('"')
  silentArgs     = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
  validExitCodes = @(0)
}
Uninstall-ChocolateyPackage @packageArgs
