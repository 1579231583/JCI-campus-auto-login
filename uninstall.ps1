<#
  uninstall.ps1 - remove the scheduled task and delete the installed files.
#>
$TaskName   = 'JCICampusAutoLogin'
$InstallDir = Join-Path $env:LOCALAPPDATA 'JCICampusAutoLogin'

schtasks /Delete /TN $TaskName /F 2>$null

if (Test-Path -LiteralPath $InstallDir) {
    Remove-Item -LiteralPath $InstallDir -Recurse -Force
}

Write-Output 'OK'
