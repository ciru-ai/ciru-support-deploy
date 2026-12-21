$ErrorActionPreference = "Stop"

$ScriptVersion = "0.1.0-fix"
$SupportBaseUrl = "https://ciru-support-deploy.vercel.app"
$ClientTag = "tag:ciru-client"

function Write-Step {
  param([Parameter(Mandatory = $true)][string]$Message)
  Write-Host ""
  Write-Host "==> $Message"
}

function Get-TailscalePath {
  $candidates = @(
    (Join-Path $env:ProgramFiles "Tailscale\tailscale.exe"),
    (Join-Path ${env:ProgramFiles(x86)} "Tailscale\tailscale.exe")
  )

  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) {
      return $candidate
    }
  }

  $command = Get-Command "tailscale.exe" -ErrorAction SilentlyContinue
  if ($command) {
    return $command.Source
  }

  throw "Tailscale is not installed or tailscale.exe is not on PATH. Install Tailscale, then run this command again."
}

function New-RandomHexSuffix {
  $bytes = New-Object byte[] 3
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  try {
    $rng.GetBytes($bytes)
  } finally {
    $rng.Dispose()
  }
  return (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
}

function Get-SupportAccessCode {
  $code = if ($env:CIRU_SUPPORT_CODE) { [string]$env:CIRU_SUPPORT_CODE } else { "" }
  $code = $code.Trim().ToUpperInvariant() -replace "[^A-Z0-9-]", ""
  if (-not [string]::IsNullOrWhiteSpace($code)) {
    return $code
  }

  $entered = Read-Host "Enter Ciru support access code"
  $entered = $entered.Trim().ToUpperInvariant() -replace "[^A-Z0-9-]", ""
  if ([string]::IsNullOrWhiteSpace($entered)) {
    throw "Ciru support access code is required."
  }

  return $entered
}

function Get-CiruAuthKey {
  param([Parameter(Mandatory = $true)][string]$AccessCode)

  Write-Step "Requesting fresh Ciru Tailscale access."
  $body = @{
    accessCode = $AccessCode
    computerName = $env:COMPUTERNAME
    windowsUser = $env:USERNAME
    os = "windows"
    scriptVersion = $ScriptVersion
  } | ConvertTo-Json -Compress

  try {
    $response = Invoke-RestMethod -Uri "$SupportBaseUrl/api/auth-key" -Method Post -Body $body -ContentType "application/json"
  } catch {
    throw "Unable to get Ciru support access. Details: $($_.Exception.Message)"
  }

  if (-not $response.authKey) {
    throw "Ciru support access was not approved. Check the access code and try again."
  }

  if ($response.tag) {
    $script:ClientTag = [string]$response.tag
  }

  return [string]$response.authKey
}

function Reset-CiruTailscale {
  param(
    [Parameter(Mandatory = $true)][string]$TailscalePath,
    [Parameter(Mandatory = $true)][string]$AuthKey
  )

  Write-Step "Logging out of the current Tailscale account."
  try {
    & $TailscalePath logout | Out-Null
  } catch {
    Write-Host "No existing Tailscale login was active, continuing."
  }

  Write-Step "Connecting this computer to Ciru support."
  Start-Service -Name "Tailscale" -ErrorAction SilentlyContinue
  $baseHostname = ("ciru-support-" + $env:COMPUTERNAME.ToLowerInvariant()) -replace "[^a-z0-9-]", "-"
  if ($baseHostname.Length -gt 50) {
    $baseHostname = $baseHostname.Substring(0, 50).TrimEnd("-")
  }
  $hostname = "$baseHostname-$(New-RandomHexSuffix)"

  & $TailscalePath up `
    --auth-key $AuthKey `
    --hostname $hostname `
    --advertise-tags $ClientTag `
    --accept-routes=false `
    --accept-dns=false
}

function Get-TailscaleIpv4 {
  param([Parameter(Mandatory = $true)][string]$TailscalePath)

  try {
    $ips = @(& $TailscalePath ip -4)
    return ($ips | Where-Object { $_ -like "100.*" } | Select-Object -First 1)
  } catch {
    return ""
  }
}

try {
  Write-Step "Starting Ciru Tailscale repair."
  $tailscalePath = Get-TailscalePath
  $accessCode = Get-SupportAccessCode
  $authKey = Get-CiruAuthKey -AccessCode $accessCode
  Reset-CiruTailscale -TailscalePath $tailscalePath -AuthKey $authKey

  $tailscaleIp = Get-TailscaleIpv4 -TailscalePath $tailscalePath
  Write-Host ""
  Write-Host "Ciru Tailscale repair is complete. Please keep this window open."
  Write-Host "Computer name: $env:COMPUTERNAME"
  if ($tailscaleIp) {
    Write-Host "Tailscale IP: $tailscaleIp"
  }
} catch {
  Write-Host ""
  Write-Host "Ciru Tailscale repair failed."
  Write-Host $_.Exception.Message
  exit 1
}
