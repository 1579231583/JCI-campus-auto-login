<#
  JCU-campus-auto-login
  Auto-login for Dr.COM campus network portals (Windows).

  Files (in install dir):
    config.json   - non-secret settings
    password.enc  - DPAPI-encrypted password (created by install.ps1)

  Run once; a scheduled task triggers it at logon. Safe to run repeatedly.
  Two phases:
    1) wait for the portal to become reachable (Wi-Fi may still be connecting)
    2) if offline, log in
#>

$ErrorActionPreference = 'Stop'
$ScriptDir  = $PSScriptRoot
$ConfigPath = Join-Path $ScriptDir 'config.json'
$SecretPath = Join-Path $ScriptDir 'password.enc'

# ---------------------------------------------------------------- config
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    Write-Output 'config.json not found.'
    exit 2
}
if (-not (Test-Path -LiteralPath $SecretPath)) {
    Write-Output 'password.enc not found.'
    exit 2
}

$cfg = Get-Content -Raw -LiteralPath $ConfigPath -Encoding UTF8 | ConvertFrom-Json

$Portal        = [string]$cfg.portal
$Port          = if ($cfg.port) { [int]$cfg.port } else { 801 }
$Username      = [string]$cfg.username
$Prefix        = if ($null -ne $cfg.accountPrefix) { [string]$cfg.accountPrefix } else { ',0,' }
$MaxRetries    = if ($cfg.maxRetries) { [int]$cfg.maxRetries } else { 5 }
$RetryBaseSec  = if ($cfg.retryIntervalSec) { [int]$cfg.retryIntervalSec } else { 8 }
$TimeoutSec    = if ($cfg.timeoutSec) { [int]$cfg.timeoutSec } else { 8 }
$NetWaitMin    = if ($cfg.networkWaitMinutes) { [double]$cfg.networkWaitMinutes } else { 5 }
$LogMaxMb      = if ($cfg.logMaxSizeMb) { [double]$cfg.logMaxSizeMb } else { 1 }
$LogFile       = Join-Path $ScriptDir 'login.log'

# ------------------------------------------------------------ logging
function Write-Log([string]$msg) {
    try {
        $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
        if ($LogMaxMb -gt 0) {
            $fi = Get-Item -LiteralPath $LogFile -ErrorAction SilentlyContinue
            if ($fi -and $fi.Length -gt ($LogMaxMb * 1MB)) {
                $tail = Get-Content -LiteralPath $LogFile -Tail 200 -Encoding UTF8
                Set-Content -LiteralPath $LogFile -Value $tail -Encoding UTF8
            }
        }
    } catch { }
}

# ------------------------------------------------------------ password (DPAPI)
function Get-Password {
    Add-Type -AssemblyName System.Security -ErrorAction SilentlyContinue
    $enc = [IO.File]::ReadAllBytes($SecretPath)
    $dec = [Security.Cryptography.ProtectedData]::Unprotect($enc, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    return [Text.Encoding]::UTF8.GetString($dec)
}

# ------------------------------------------------------------ portal helpers
function Get-JsonpObject([string]$body) {
    if (-not $body) { return $null }
    $m = [regex]::Match($body, '\{.*\}')
    if ($m.Success) { return $m.Value }
    return $null
}

function Get-ChkStatus {
    $v = Get-Random -Minimum 1000 -Maximum 9999
    $url = "http://$Portal/drcom/chkstatus?callback=cb&jsVersion=4.X&v=$v"
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $TimeoutSec
        $json = Get-JsonpObject $r.Content
        if (-not $json) { return $null }
        return ($json | ConvertFrom-Json)
    } catch { return $null }
}

function Invoke-CampusLogin([string]$ip, [string]$mac, [string]$password) {
    $account = $Prefix + $Username
    $encAccount  = [uri]::EscapeDataString($account)
    $encPassword = [uri]::EscapeDataString($password)
    $v = Get-Random -Minimum 1000 -Maximum 9999
    $url = "http://$Portal`:$Port/eportal/portal/login" +
           "?login_method=1" +
           "&user_account=$encAccount" +
           "&user_password=$encPassword" +
           "&wlan_user_ip=$ip" +
           "&wlan_user_ipv6=" +
           "&wlan_user_mac=$mac" +
           "&wlan_ac_ip=$Portal" +
           "&wlan_ac_name=" +
           "&jsVersion=4.X" +
           "&terminal_type=1" +
           "&lang=zh" +
           "&v=$v"
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec $TimeoutSec
        $json = Get-JsonpObject $r.Content
        if (-not $json) { return $null }
        return ($json | ConvertFrom-Json)
    } catch { return $null }
}

# ------------------------------------------------------------ main
Write-Log '===== start ====='

$password = Get-Password

# Phase 1: wait for the portal to be reachable (Wi-Fi may still be connecting after boot)
$deadline    = (Get-Date).AddMinutes($NetWaitMin)
$progressTick = (Get-Date).AddSeconds(-1)
$chk = $null
while ((Get-Date) -lt $deadline) {
    $chk = Get-ChkStatus
    if ($null -ne $chk) { break }
    if ((Get-Date) -ge $progressTick) {
        Write-Log 'network not ready yet, waiting...'
        $progressTick = (Get-Date).AddSeconds(30)
    }
    Start-Sleep -Seconds 10
}

if ($null -eq $chk) {
    Write-Log 'portal unreachable after waiting; not on campus network, skip'
    exit 0
}

if ($chk.result -eq 1 -or $chk.result -eq '1') {
    Write-Log 'already online'
    exit 0
}

# Phase 2: offline -> log in (a few retries for transient failures)
for ($i = 1; $i -le $MaxRetries; $i++) {
    $ip = $chk.ss5
    if (-not $ip -or $ip -eq '000.000.000.000') { $ip = $chk.v4ip }
    if (-not $ip -or $ip -eq '000.000.000.000') {
        Write-Log ("[{0}/{1}] no terminal IP yet" -f $i, $MaxRetries)
        Start-Sleep -Seconds $RetryBaseSec
        $chk = Get-ChkStatus
        if ($null -eq $chk) { Write-Log 'portal unreachable during retry'; exit 0 }
        if ($chk.result -eq 1 -or $chk.result -eq '1') { Write-Log 'already online'; exit 0 }
        continue
    }

    $mac = $chk.ss1
    if (-not $mac -or $mac -eq '000000000000') { $mac = $chk.olmac }
    if (-not $mac -or $mac -eq '000000000000') { $mac = '000000000000' }
    $mac = ($mac -replace '[:-]', '')

    $res = Invoke-CampusLogin $ip $mac $password

    if ($null -eq $res) {
        Write-Log ("[{0}/{1}] login request failed" -f $i, $MaxRetries)
    } elseif ($res.result -eq 1 -or $res.result -eq '1' -or $res.result -eq 'ok') {
        Write-Log 'login success'
        exit 0
    } elseif ($res.ret_code -eq 2) {
        Write-Log 'already online (ret_code 2)'
        exit 0
    } else {
        Write-Log ("login rejected: result={0} ret_code={1} msg={2}" -f $res.result, $res.ret_code, ([string]$res.msg))
        exit 1
    }

    Start-Sleep -Seconds $RetryBaseSec
    $chk = Get-ChkStatus
    if ($null -eq $chk) { Write-Log 'portal unreachable during retry'; exit 0 }
    if ($chk.result -eq 1 -or $chk.result -eq '1') { Write-Log 'already online'; exit 0 }
}

Write-Log ("gave up after {0} attempts" -f $MaxRetries)
exit 1
