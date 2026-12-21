$ErrorActionPreference = "Stop"

$ScriptVersion = "0.1.0"
$SupportBaseUrl = "https://ciru-support-deploy.vercel.app"
$SupportRoot = Join-Path $env:ProgramData "CiruSupport"
$LogPath = Join-Path $SupportRoot "support.log"
$CleanupPath = Join-Path $SupportRoot "cleanup.ps1"
$SupportUser = "CiruSupport"
$ClientTag = "tag:ciru-client"
$SupportAccessCode = if ($CiruSupportAccessCode) { [string]$CiruSupportAccessCode } elseif ($env:CIRU_SUPPORT_CODE) { [string]$env:CIRU_SUPPORT_CODE } else { "" }
$SupportAccessCode = $SupportAccessCode.Trim().ToUpperInvariant() -replace "[^A-Z0-9-]", ""
$CiruSshPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILTnOfXtBh1bZ+hTsPZYmMo3UpyhE2Q+YIk0bES/dUkH crown-desktop"

function Write-Step {
  param([Parameter(Mandatory = $true)][string]$Message)
  Write-Host "[Ciru] $Message"
}

function Test-Administrator {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = [Security.Principal.WindowsPrincipal]::new($identity)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function New-SupportPassword {
  $bytes = [byte[]]::new(24)
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try {
    $rng.GetBytes($bytes)
  } finally {
    $rng.Dispose()
  }
  return ([Convert]::ToBase64String($bytes) + "aA1!")
}

function New-RandomHexSuffix {
  $bytes = [byte[]]::new(3)
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try {
    $rng.GetBytes($bytes)
  } finally {
    $rng.Dispose()
  }

  return (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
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

  return $null
}

function Install-TailscaleIfMissing {
  $tailscale = Get-TailscalePath
  if ($tailscale) {
    return $tailscale
  }

  Write-Step "Installing Tailscale."
  $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
  if (-not $winget) {
    throw "winget is not available. Please install Tailscale from https://tailscale.com/download/windows and run this command again."
  }

  & $winget.Source install --id Tailscale.Tailscale -e --accept-package-agreements --accept-source-agreements | Out-Null
  Start-Sleep -Seconds 5

  $tailscale = Get-TailscalePath
  if (-not $tailscale) {
    throw "Tailscale install did not complete. Please install Tailscale from https://tailscale.com/download/windows and run this command again."
  }

  return $tailscale
}

function Get-CiruAuthKey {
  Write-Step "Requesting secure support access."
  if ([string]::IsNullOrWhiteSpace($SupportAccessCode)) {
    throw "Ciru support access code is missing. Enter the code at support.ciru.ai and copy the generated command again."
  }

  $body = @{
    accessCode = $SupportAccessCode
    computerName = $env:COMPUTERNAME
    windowsUser = $env:USERNAME
    scriptVersion = $ScriptVersion
  } | ConvertTo-Json -Compress

  try {
    $response = Invoke-RestMethod -Uri "$SupportBaseUrl/api/auth-key" -Method Post -Body $body -ContentType "application/json"
  } catch {
    throw "Unable to get Ciru support access. Please contact Ciru and ask for a support invite link. Details: $($_.Exception.Message)"
  }

  if (-not $response.authKey) {
    throw "Ciru support access is not configured yet. Please contact Ciru and ask for a support invite link."
  }

  if ($response.tag) {
    $script:ClientTag = [string]$response.tag
  }

  return [string]$response.authKey
}

function Connect-Tailscale {
  param(
    [Parameter(Mandatory = $true)][string]$TailscalePath,
    [Parameter(Mandatory = $true)][string]$AuthKey
  )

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

function Install-OpenSshServer {
  Write-Step "Configuring Windows OpenSSH Server."
  $capabilityName = "OpenSSH.Server~~~~0.0.1.0"
  $capability = Get-WindowsCapability -Online -Name $capabilityName
  $state = if ($capability) { $capability.State } else { "Unknown" }
  Write-Host "OpenSSH.Server current state: $state"

  if ($capability.State -ne "Installed") {
    Write-Host "Installing OpenSSH Server optional feature. Windows may take several minutes here."
    Write-Host "This is a Windows Optional Features operation. The script will keep printing status while Windows works."
    Write-Host "If it appears stuck, press Ctrl+C to stop and install OpenSSH Server manually from Settings."

    $job = Start-Job -ScriptBlock {
      param([string]$Name)
      Add-WindowsCapability -Online -Name $Name
    } -ArgumentList $capabilityName

    $startedAt = Get-Date
    while ($job.State -eq "Running") {
      $elapsed = [int]((Get-Date) - $startedAt).TotalSeconds
      $minutes = [math]::Floor($elapsed / 60)
      $seconds = $elapsed % 60
      Write-Host ("OpenSSH install still running... {0}m {1}s elapsed. Waiting on Windows Optional Features." -f $minutes, $seconds)

      if ($elapsed -eq 120) {
        Write-Host "This is longer than usual on a fast computer, but Windows may still be downloading or servicing the optional feature."
      }

      if ($elapsed -eq 300) {
        Write-Host "This is probably stuck if there has been no Windows activity. You can press Ctrl+C, then install OpenSSH Server manually in Settings > System > Optional features."
      }

      Start-Sleep -Seconds 15
    }

    $installOutput = Receive-Job $job -ErrorAction SilentlyContinue
    $jobError = $job.ChildJobs[0].JobStateInfo.Reason
    $jobState = $job.State
    Remove-Job $job -Force -ErrorAction SilentlyContinue

    if ($jobState -ne "Completed") {
      $detail = if ($jobError) { $jobError.Message } else { "Unknown Windows optional feature error." }
      throw "Windows OpenSSH Server install failed. Details: $detail"
    }

    if ($installOutput) {
      $installOutput | Format-List | Out-String | Write-Host
    }

    $capability = Get-WindowsCapability -Online -Name $capabilityName -ErrorAction SilentlyContinue
    $state = if ($capability) { $capability.State } else { "Unknown" }
    Write-Host "OpenSSH.Server state after install attempt: $state"
  }

  $sshdService = Get-Service sshd -ErrorAction SilentlyContinue
  if (-not $sshdService) {
    Write-Host "OpenSSH service was not registered yet. Checking for sshd.exe."
    $sshdPath = Join-Path $env:WINDIR "System32\OpenSSH\sshd.exe"
    if (Test-Path -LiteralPath $sshdPath) {
      Write-Host "Registering sshd service from $sshdPath."
      New-Service -Name sshd -BinaryPathName $sshdPath -DisplayName "OpenSSH SSH Server" -StartupType Automatic | Out-Null
    } else {
      $capability = Get-WindowsCapability -Online -Name $capabilityName -ErrorAction SilentlyContinue
      $state = if ($capability) { $capability.State } else { "Unknown" }
      throw "Windows OpenSSH Server did not finish installing. Current OpenSSH.Server state: $state. Open Settings > System > Optional features > View features, install OpenSSH Server, then run the Ciru command again."
    }
  }

  Write-Host "Starting sshd service."
  Start-Service sshd
  $sshdService = Get-Service sshd -ErrorAction SilentlyContinue
  if (-not $sshdService -or $sshdService.Status -ne "Running") {
    $status = if ($sshdService) { $sshdService.Status } else { "Missing" }
    throw "OpenSSH service did not start. Current sshd service status: $status."
  }

  Set-Service -Name sshd -StartupType Automatic
  Write-Host "OpenSSH service is running and set to start automatically."
}

function Get-LocalAdministratorsGroupName {
  $sid = [Security.Principal.SecurityIdentifier]::new("S-1-5-32-544")
  return $sid.Translate([Security.Principal.NTAccount]).Value.Split("\")[-1]
}

function Ensure-SupportUser {
  Write-Step "Creating Ciru support account."
  $password = ConvertTo-SecureString (New-SupportPassword) -AsPlainText -Force
  $existing = Get-LocalUser -Name $SupportUser -ErrorAction SilentlyContinue

  if ($existing) {
    Set-LocalUser -Name $SupportUser -Password $password
    Enable-LocalUser -Name $SupportUser
  } else {
    New-LocalUser -Name $SupportUser -Password $password -FullName "Ciru Support" -Description "Temporary account for Ciru remote support." | Out-Null
  }

  $adminGroup = Get-LocalAdministratorsGroupName
  Add-LocalGroupMember -Group $adminGroup -Member $SupportUser -ErrorAction SilentlyContinue
}

function Upsert-SshdGlobalOption {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Key,
    [Parameter(Mandatory = $true)][string]$Value
  )

  $lines = @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)
  $matchIndex = -1
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match "^\s*Match\s+") {
      $matchIndex = $i
      break
    }
  }

  if ($matchIndex -ge 0) {
    if ($matchIndex -eq 0) {
      $before = @()
    } else {
      $before = @($lines[0..($matchIndex - 1)])
    }
    $after = @($lines[$matchIndex..($lines.Count - 1)])
  } else {
    $before = $lines
    $after = @()
  }

  $found = $false
  $before = @($before | ForEach-Object {
    if ($_ -match "^\s*#?\s*$([regex]::Escape($Key))\s+") {
      $found = $true
      "$Key $Value"
    } else {
      $_
    }
  })

  if (-not $found) {
    $before += "$Key $Value"
  }

  @($before + $after) | Set-Content -LiteralPath $Path -Encoding ascii
}

function Configure-SshAccess {
  if ($CiruSshPublicKey -like "*REPLACE_WITH_CIRU_PUBLIC_SSH_KEY*") {
    throw "Ciru SSH public key has not been configured in start.ps1."
  }

  Write-Step "Installing Ciru SSH key."
  $sshProgramData = Join-Path $env:ProgramData "ssh"
  New-Item -ItemType Directory -Path $sshProgramData -Force | Out-Null

  $adminKeysPath = Join-Path $sshProgramData "administrators_authorized_keys"
  $existingKeys = @()
  if (Test-Path -LiteralPath $adminKeysPath) {
    $existingKeys = @(Get-Content -LiteralPath $adminKeysPath)
  }

  if ($existingKeys -notcontains $CiruSshPublicKey) {
    $existingKeys += $CiruSshPublicKey
    $existingKeys | Set-Content -LiteralPath $adminKeysPath -Encoding ascii
  }

  & icacls.exe $adminKeysPath /inheritance:r /grant "*S-1-5-18:F" /grant "*S-1-5-32-544:F" | Out-Null

  $sshdConfig = Join-Path $sshProgramData "sshd_config"
  if (-not (Test-Path -LiteralPath $sshdConfig)) {
    New-Item -ItemType File -Path $sshdConfig -Force | Out-Null
  }

  Upsert-SshdGlobalOption -Path $sshdConfig -Key "PubkeyAuthentication" -Value "yes"
  Upsert-SshdGlobalOption -Path $sshdConfig -Key "PasswordAuthentication" -Value "no"
  Restart-Service sshd
}

function Ensure-SshFirewallRule {
  Write-Step "Restricting SSH firewall access to Tailscale."
  $ruleName = "CiruSupport-OpenSSH-Tailscale"
  $existing = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue

  if (-not $existing) {
    New-NetFirewallRule `
      -Name $ruleName `
      -DisplayName "Ciru Support OpenSSH (Tailscale only)" `
      -Direction Inbound `
      -Enabled True `
      -Protocol TCP `
      -LocalPort 22 `
      -Action Allow `
      -RemoteAddress "100.64.0.0/10" `
      -Profile Any | Out-Null
  } else {
    Set-NetFirewallRule -Name $ruleName -Enabled True -Direction Inbound -Action Allow -Profile Any
    Set-NetFirewallPortFilter -AssociatedNetFirewallRule $existing -Protocol TCP -LocalPort 22
    Set-NetFirewallAddressFilter -AssociatedNetFirewallRule $existing -RemoteAddress "100.64.0.0/10"
  }
}

function Write-CleanupScript {
  $publicKeyLiteral = $CiruSshPublicKey.Replace("'", "''")
  $cleanup = @"
`$ErrorActionPreference = "Continue"
`$supportUser = "$SupportUser"
`$supportRoot = "$SupportRoot"
`$publicKey = '$publicKeyLiteral'
`$adminKeysPath = Join-Path `$env:ProgramData "ssh\administrators_authorized_keys"

if (Test-Path -LiteralPath `$adminKeysPath) {
  `$keys = @(Get-Content -LiteralPath `$adminKeysPath | Where-Object { `$_ -ne `$publicKey })
  `$keys | Set-Content -LiteralPath `$adminKeysPath -Encoding ascii
}

Remove-LocalUser -Name `$supportUser -ErrorAction SilentlyContinue
Remove-NetFirewallRule -Name "CiruSupport-OpenSSH-Tailscale" -ErrorAction SilentlyContinue

`$tailscale = Get-Command "tailscale.exe" -ErrorAction SilentlyContinue
if (`$tailscale) {
  & `$tailscale.Source logout
}

Restart-Service sshd -ErrorAction SilentlyContinue
Remove-Item -LiteralPath `$supportRoot -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "Ciru support cleanup is complete."
"@

  $cleanup | Set-Content -LiteralPath $CleanupPath -Encoding ascii
}

function Get-TailscaleIpv4 {
  param([Parameter(Mandatory = $true)][string]$TailscalePath)

  try {
    $ips = @(& $TailscalePath ip -4)
    return ($ips | Where-Object { $_ -like "100.*" } | Select-Object -First 1)
  } catch {
    return $null
  }
}

if (-not (Test-Administrator)) {
  Write-Host "Please right-click the Windows Start button, choose Terminal (Admin), and run the Ciru command again."
  exit 1
}

New-Item -ItemType Directory -Path $SupportRoot -Force | Out-Null
Start-Transcript -Path $LogPath -Append | Out-Null

try {
  Write-Step "Starting Ciru remote support setup."
  $tailscalePath = Install-TailscaleIfMissing
  $authKey = Get-CiruAuthKey
  Connect-Tailscale -TailscalePath $tailscalePath -AuthKey $authKey
  Install-OpenSshServer
  Ensure-SupportUser
  Configure-SshAccess
  Ensure-SshFirewallRule
  Write-CleanupScript

  $tailscaleIp = Get-TailscaleIpv4 -TailscalePath $tailscalePath
  Write-Host ""
  Write-Host "Ciru support is connected. Please keep this window open until Ciru confirms the repair is complete."
  Write-Host ""
  Write-Host "Computer name: $env:COMPUTERNAME"
  if ($tailscaleIp) {
    Write-Host "Tailscale IP: $tailscaleIp"
  }
  Write-Host "Cleanup script: $CleanupPath"
} catch {
  Write-Host ""
  Write-Host "Ciru support setup could not finish."
  Write-Host $_.Exception.Message
  Write-Host "Log file: $LogPath"
  exit 1
} finally {
  Stop-Transcript | Out-Null
}

