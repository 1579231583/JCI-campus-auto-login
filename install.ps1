<#
  install.ps1 - performs the actual install (called by the setup GUI, or run manually).
  Reads username + password from stdin (two lines), installs everything to
  %LOCALAPPDATA%\JCICampusAutoLogin, and registers the at-logon task.
  The password is DPAPI-encrypted and never written in plaintext.
#>
$ErrorActionPreference = 'Stop'

$InstallDir = Join-Path $env:LOCALAPPDATA 'JCICampusAutoLogin'
$TaskName   = 'JCICampusAutoLogin'

$SrcScript = Join-Path $PSScriptRoot 'campus-login.ps1'
$SrcVbs    = Join-Path $PSScriptRoot 'run-hidden.vbs'
$Example   = Join-Path $PSScriptRoot 'config.example.json'

# ---- read username + password from stdin (written by the GUI) ----
$username = ([Console]::In.ReadLine()).Trim()
$password = [Console]::In.ReadLine()

if (-not $username) { Write-Output 'ERROR: username is empty'; exit 1 }
if (-not $password) { Write-Output 'ERROR: password is empty'; exit 1 }
if (-not (Test-Path -LiteralPath $SrcScript)) { Write-Output 'ERROR: campus-login.ps1 missing'; exit 1 }
if (-not (Test-Path -LiteralPath $SrcVbs))    { Write-Output 'ERROR: run-hidden.vbs missing'; exit 1 }

# ---- 1. install dir + copy working files ----
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
Copy-Item -LiteralPath $SrcScript -Destination (Join-Path $InstallDir 'campus-login.ps1') -Force
Copy-Item -LiteralPath $SrcVbs    -Destination (Join-Path $InstallDir 'run-hidden.vbs')    -Force

# ---- 2. config.json (base from example, override username) ----
if (Test-Path -LiteralPath $Example) {
    $cfg = Get-Content -Raw -LiteralPath $Example -Encoding UTF8 | ConvertFrom-Json
} else {
    $cfg = [pscustomobject]@{
        portal='172.29.0.2'; port=801; accountPrefix=',0,';
        maxRetries=10; retryIntervalSec=8; timeoutSec=8; logMaxSizeMb=1
    }
}
$cfg.username = $username
$cfg | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $InstallDir 'config.json') -Encoding UTF8

# ---- 3. password -> DPAPI (machine + user bound) ----
Add-Type -AssemblyName System.Security
$enc = [Security.Cryptography.ProtectedData]::Protect(
    [Text.Encoding]::UTF8.GetBytes($password), $null,
    [Security.Cryptography.DataProtectionScope]::CurrentUser)
[IO.File]::WriteAllBytes((Join-Path $InstallDir 'password.enc'), $enc)

# ---- 4. register at-logon task (silent via wscript) ----
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$action    = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$(Join-Path $InstallDir 'run-hidden.vbs')`""
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$settings  = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Force | Out-Null

Write-Output 'OK'
