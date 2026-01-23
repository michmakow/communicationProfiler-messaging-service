param(
  [string]$InfraOutputsPath,
  [string]$ConfigPath = ".\\deploy.settings.json",
  [string]$Configuration = "Release",
  [string]$ResourceGroup,
  [string]$MessagingAppName,
  [string]$MessagingAppInsightsName,
  [string]$KeyVaultName,
  [switch]$EnsureKeyVaultAccess,
  [string]$KeyVaultPrincipalObjectId,
  [string]$SmtpHost,
  [string]$SmtpPort,
  [string]$SmtpUseSsl,
  [string]$SmtpUserName,
  [string]$SmtpPassword,
  [string]$SmtpFromAddress,
  [string]$SmtpFromName,
  [string]$SmtpToAddress
)

$ErrorActionPreference = "Stop"

$script:Step = 0
$script:CurrentStep = "startup"

function Write-Step {
  param([string]$Message)

  $script:Step += 1
  $script:CurrentStep = $Message
  $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  Write-Host ("[{0}] Step {1:D2}: {2}" -f $timestamp, $script:Step, $Message)
}

function Select-FirstAzPath {
  param([object]$Path)

  if ($Path -is [System.Array]) {
    return ($Path | Where-Object { $_ } | Select-Object -First 1)
  }

  return $Path
}

function Test-AzCliPython {
  param([string]$AzPath)

  if ([string]::IsNullOrWhiteSpace($AzPath)) {
    return $false
  }

  if (-not $AzPath.EndsWith(".cmd", [System.StringComparison]::OrdinalIgnoreCase)) {
    return $true
  }

  $pythonPath = Join-Path (Split-Path $AzPath -Parent) "..\\python.exe"
  return (Test-Path $pythonPath)
}

function Resolve-AzCliPath {
  param([string]$PreferredPath)

  $PreferredPath = Select-FirstAzPath $PreferredPath
  if (-not [string]::IsNullOrWhiteSpace($PreferredPath)) {
    if (-not (Test-Path $PreferredPath)) {
      throw "AZ_CLI_PATH was set but not found: $PreferredPath"
    }
    if (-not (Test-AzCliPython $PreferredPath)) {
      throw "AZ_CLI_PATH points to az.cmd without python.exe next to it: $PreferredPath"
    }
    return $PreferredPath
  }

  $commands = Get-Command az -CommandType Application -ErrorAction SilentlyContinue
  if (-not $commands) {
    throw "Azure CLI (az) not found on PATH."
  }

  $resolved = $null
  foreach ($candidate in @($commands)) {
    $candidatePath = Select-FirstAzPath $candidate.Source
    if (Test-AzCliPython $candidatePath) {
      $resolved = $candidatePath
      break
    }
  }
  if (-not $resolved) {
    $resolved = Select-FirstAzPath (($commands | Select-Object -First 1).Source)
  }
  if (Test-AzCliPython $resolved) {
    $x64Candidate = "C:\\Program Files\\Microsoft SDKs\\Azure\\CLI2\\wbin\\az.cmd"
    if ($resolved -like "C:\\Program Files (x86)\\*" -and (Test-AzCliPython $x64Candidate)) {
      Write-Host "Using 64-bit Azure CLI at $x64Candidate."
      return $x64Candidate
    }
    return $resolved
  }

  $candidates = @(
    "C:\\Program Files\\Microsoft SDKs\\Azure\\CLI2\\wbin\\az.cmd",
    "C:\\Program Files (x86)\\Microsoft SDKs\\Azure\\CLI2\\wbin\\az.cmd"
  ) | Where-Object { Test-AzCliPython $_ }

  if ($candidates.Count -gt 0) {
    if ($resolved -ne $candidates[0]) {
      Write-Host "Using Azure CLI at $($candidates[0])."
    }
    return $candidates[0]
  }

  throw "Azure CLI is installed but python.exe is missing next to az.cmd. Reinstall Azure CLI or set AZ_CLI_PATH to a working az.cmd."
}

$script:AzCliPath = Resolve-AzCliPath $env:AZ_CLI_PATH
$script:AzCliPython = $null
if ($script:AzCliPath -and $script:AzCliPath.EndsWith(".cmd", [System.StringComparison]::OrdinalIgnoreCase)) {
  $pythonPath = Join-Path (Split-Path $script:AzCliPath -Parent) "..\\python.exe"
  if (Test-Path $pythonPath) {
    $script:AzCliPython = $pythonPath
    $env:AZ_INSTALLER = "MSI"
  } else {
    throw "Azure CLI python.exe not found at $pythonPath."
  }
}

function az {
  param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)

  $flattenedArgs = @()
  foreach ($arg in $Args) {
    if ($arg -is [System.Array] -and -not ($arg -is [string])) {
      foreach ($item in $arg) {
        $flattenedArgs += $item
      }
    } else {
      $flattenedArgs += $arg
    }
  }

  if ($script:AzCliPython) {
    & $script:AzCliPython -IBm azure.cli @flattenedArgs
    return
  }

  & $script:AzCliPath @flattenedArgs
}

function ConvertFrom-AzJson {
  param(
    [string]$Raw,
    [string]$Context
  )

  if ([string]::IsNullOrWhiteSpace($Raw)) {
    throw "Azure CLI returned no output for $Context."
  }

  $trimmed = $Raw.Trim()
  try {
    return $trimmed | ConvertFrom-Json
  } catch {
    $objectMatch = [regex]::Match($trimmed, '(?s)\{.*\}\s*$')
    if ($objectMatch.Success) {
      return $objectMatch.Value | ConvertFrom-Json
    }
    $arrayMatch = [regex]::Match($trimmed, '(?s)\[.*\]\s*$')
    if ($arrayMatch.Success) {
      return $arrayMatch.Value | ConvertFrom-Json
    }
    $tailStart = [Math]::Max(0, $trimmed.Length - 200)
    $tail = $trimmed.Substring($tailStart)
    throw "Failed to parse JSON from Azure CLI output for $Context. Output tail: $tail"
  }
}

function Invoke-AzCli {
  param(
    [string[]]$Args,
    [string]$Context,
    [switch]$AllowFailure
  )

  $stderrFile = [System.IO.Path]::GetTempFileName()
  try {
    $output = az @Args 2> $stderrFile | Out-String
    $errorText = Get-Content $stderrFile -Raw
  } finally {
    Remove-Item -Force $stderrFile -ErrorAction SilentlyContinue
  }

  $result = [pscustomobject]@{
    ExitCode = $LASTEXITCODE
    Output = $output
    Error = $errorText
  }

  if ($result.ExitCode -ne 0) {
    $stepInfo = ""
    if (-not [string]::IsNullOrWhiteSpace($script:CurrentStep)) {
      $stepInfo = " Step: $script:CurrentStep."
    }
    Write-Host ("Azure CLI failed.{0} Context: {1}" -f $stepInfo, $Context)
    if (-not [string]::IsNullOrWhiteSpace($result.Error)) {
      Write-Host $result.Error.TrimEnd()
    }
    if (-not [string]::IsNullOrWhiteSpace($result.Output)) {
      Write-Host $result.Output.TrimEnd()
    }
    if (-not $AllowFailure) {
      throw "Azure CLI failed during $Context."
    }
  }

  return $result
}

function Get-AzAccountInfo {
  $accountJson = az account show --output json | Out-String
  if ($LASTEXITCODE -ne 0) {
    return $null
  }

  try {
    return $accountJson | ConvertFrom-Json
  } catch {
    return $null
  }
}

function Resolve-PrincipalInfo {
  param(
    [string]$ExplicitObjectId,
    [object]$Account
  )

  if (-not [string]::IsNullOrWhiteSpace($ExplicitObjectId)) {
    return [pscustomobject]@{
      ObjectId = $ExplicitObjectId.Trim()
      Type = $null
    }
  }

  if (-not $Account -or -not $Account.user) {
    return $null
  }

  $accountType = $Account.user.type
  $accountName = $Account.user.name
  if ([string]::IsNullOrWhiteSpace($accountType) -or [string]::IsNullOrWhiteSpace($accountName)) {
    return $null
  }

  if ($accountType -eq "user") {
    $objectId = (az ad signed-in-user show --query "id" --output tsv) | Out-String
    if ($LASTEXITCODE -ne 0) {
      return $null
    }
    $objectId = $objectId.Trim()
    if ([string]::IsNullOrWhiteSpace($objectId)) {
      return $null
    }
    return [pscustomobject]@{
      ObjectId = $objectId
      Type = "User"
    }
  }

  if ($accountType -eq "servicePrincipal") {
    $objectId = (az ad sp show --id $accountName --query "id" --output tsv) | Out-String
    if ($LASTEXITCODE -ne 0) {
      return $null
    }
    $objectId = $objectId.Trim()
    if ([string]::IsNullOrWhiteSpace($objectId)) {
      return $null
    }
    return [pscustomobject]@{
      ObjectId = $objectId
      Type = "ServicePrincipal"
    }
  }

  return $null
}

function Ensure-KeyVaultSecretsOfficerRole {
  param(
    [string]$ResourceGroup,
    [string]$KeyVaultName,
    [string]$PrincipalObjectId
  )

  if (-not $EnsureKeyVaultAccess) {
    return
  }

  if ([string]::IsNullOrWhiteSpace($KeyVaultName)) {
    Write-Host "Warning: Key Vault name missing. Skipping role assignment."
    return
  }

  $account = Get-AzAccountInfo
  if (-not $account) {
    Write-Host "Warning: Unable to read Azure account info. Skipping Key Vault role assignment."
    return
  }

  $subscriptionId = $account.id
  if ([string]::IsNullOrWhiteSpace($subscriptionId)) {
    Write-Host "Warning: Subscription id missing. Skipping Key Vault role assignment."
    return
  }

  $principal = Resolve-PrincipalInfo -ExplicitObjectId $PrincipalObjectId -Account $account
  if (-not $principal) {
    Write-Host "Warning: Unable to resolve principal object id. Pass -KeyVaultPrincipalObjectId to assign Key Vault access."
    return
  }

  $scope = "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.KeyVault/vaults/$KeyVaultName"
  $roleName = "Key Vault Secrets Officer"

  $existingResult = Invoke-AzCli -Args @(
    "role", "assignment", "list",
    "--assignee-object-id", $principal.ObjectId,
    "--scope", $scope,
    "--role", $roleName,
    "--query", "[].id",
    "--output", "tsv"
  ) -Context "check Key Vault role assignment for $($principal.ObjectId)" -AllowFailure
  $existing = $existingResult.Output
  if ($existingResult.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($existing)) {
    Write-Host "Key Vault role assignment already exists for $($principal.ObjectId)."
    return
  }

  $args = @(
    "role", "assignment", "create",
    "--assignee-object-id", $principal.ObjectId,
    "--role", $roleName,
    "--scope", $scope
  )
  if ($principal.Type) {
    $args += @("--assignee-principal-type", $principal.Type)
  }

  $assignResult = Invoke-AzCli -Args $args -Context "create Key Vault role assignment for $($principal.ObjectId)" -AllowFailure
  if ($assignResult.ExitCode -ne 0) {
    Write-Host "Warning: Failed to create Key Vault role assignment. Ensure you have Owner or User Access Administrator rights."
    return
  }

  Write-Host "Key Vault role assignment created for $($principal.ObjectId)."
}

function Invoke-AzCommandWithTimeout {
  param(
    [string[]]$Args,
    [int]$TimeoutSeconds
  )

  $stdoutFile = [System.IO.Path]::GetTempFileName()
  $stderrFile = [System.IO.Path]::GetTempFileName()
  try {
    if ($script:AzCliPython) {
      $exe = $script:AzCliPython
      $argList = @("-IBm", "azure.cli") + $Args
    } else {
      $exe = $script:AzCliPath
      $argList = $Args
    }

    $process = Start-Process -FilePath $exe -ArgumentList $argList -NoNewWindow -PassThru `
      -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile

    $exited = $process.WaitForExit($TimeoutSeconds * 1000)
    if (-not $exited) {
      try {
        $process.Kill()
      } catch {
      }
      $process.WaitForExit() | Out-Null
      return [pscustomobject]@{
        TimedOut = $true
        ExitCode = $null
        Output = (Get-Content $stdoutFile -Raw)
        Error = (Get-Content $stderrFile -Raw)
      }
    }

    return [pscustomobject]@{
      TimedOut = $false
      ExitCode = $process.ExitCode
      Output = (Get-Content $stdoutFile -Raw)
      Error = (Get-Content $stderrFile -Raw)
    }
  } finally {
    Remove-Item -Force $stdoutFile, $stderrFile -ErrorAction SilentlyContinue
  }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $InfraOutputsPath) {
  $InfraOutputsPath = Join-Path $repoRoot "..\\CommunicationProfiler.Evaluation.Infrastructure\\infra.outputs.json"
}

$config = $null
if ($ConfigPath -and (Test-Path $ConfigPath)) {
  $config = Get-Content $ConfigPath | ConvertFrom-Json
}

$outputs = $null
if ($InfraOutputsPath -and (Test-Path $InfraOutputsPath)) {
  $outputs = Get-Content $InfraOutputsPath | ConvertFrom-Json
}

if (-not $config -and -not $outputs) {
  throw "Missing settings. Provide -InfraOutputsPath or -ConfigPath, or pass explicit parameters."
}

function Resolve-Value {
  param(
    [string]$Override,
    [object]$Config,
    [string]$ConfigName,
    [object]$Outputs,
    [string]$OutputsName
  )

  if ($null -ne $Override) {
    if ($Override -is [string]) {
      if (-not [string]::IsNullOrWhiteSpace($Override)) {
        return $Override
      }
    } elseif ($Override) {
      return $Override
    }
  }

  if ($Config -and ($Config.PSObject.Properties.Name -contains $ConfigName)) {
    $value = $Config.$ConfigName
    if ($value -is [string]) {
      if (-not [string]::IsNullOrWhiteSpace($value)) {
        return $value
      }
    } elseif ($value) {
      return $value
    }
  }

  if ($Outputs -and ($Outputs.PSObject.Properties.Name -contains $OutputsName)) {
    $value = $Outputs.$OutputsName
    if ($value -is [string]) {
      if (-not [string]::IsNullOrWhiteSpace($value)) {
        return $value
      }
    } elseif ($value) {
      return $value
    }
  }

  return $null
}

function Get-OutputValue {
  param(
    [object]$Outputs,
    [string]$Name
  )

  if ($Outputs -and ($Outputs.PSObject.Properties.Name -contains $Name)) {
    $value = $Outputs.$Name
    if ($value -is [string]) {
      if (-not [string]::IsNullOrWhiteSpace($value)) {
        return $value
      }
    } elseif ($value) {
      return $value
    }
  }

  return $null
}

function Ensure-TrailingSlash {
  param([string]$Value)
  if ([string]::IsNullOrWhiteSpace($Value)) {
    return $Value
  }
  return $Value.TrimEnd('/') + '/'
}

function Normalize-HttpUrl {
  param([string]$Value)
  if ([string]::IsNullOrWhiteSpace($Value)) {
    return $null
  }

  $trimmed = $Value.Trim()
  try {
    $uri = [Uri]$trimmed
    if ($uri.IsAbsoluteUri -and ($uri.Scheme -eq "http" -or $uri.Scheme -eq "https")) {
      return Ensure-TrailingSlash $trimmed
    }
  } catch {
    return $null
  }

  return $null
}

function Build-AppServiceUrl {
  param([string]$AppName)
  if ([string]::IsNullOrWhiteSpace($AppName)) {
    return $null
  }
  return Ensure-TrailingSlash "https://$AppName.azurewebsites.net"
}

function Update-EnvFile {
  param(
    [string]$Path,
    [hashtable]$Updates
  )

  $lines = @()
  if (Test-Path $Path) {
    $lines = Get-Content $Path
  }

  $updatedKeys = @{}
  $lines = $lines | ForEach-Object {
    $line = $_
    $trimmed = $line.Trim()
    if ($trimmed -eq "" -or $trimmed.StartsWith("#")) {
      return $line
    }
    if ($trimmed -match '^([A-Z0-9_]+)\\s*=\\s*(.*)$') {
      $key = $matches[1]
      if ($Updates.ContainsKey($key)) {
        $updatedKeys[$key] = $true
        return "$key=$($Updates[$key])"
      }
    }
    return $line
  }

  foreach ($entry in $Updates.GetEnumerator()) {
    if (-not $updatedKeys.ContainsKey($entry.Key)) {
      $lines += "$($entry.Key)=$($entry.Value)"
    }
  }

  Set-Content -Path $Path -Value $lines -Encoding ascii
}

function Get-AppInsightsConnectionString {
  param(
    [hashtable]$Cache,
    [string]$ResourceGroup,
    [string]$Name
  )

  if ([string]::IsNullOrWhiteSpace($Name)) {
    return $null
  }
  if ($Cache.ContainsKey($Name)) {
    return $Cache[$Name]
  }

  $result = Invoke-AzCli -Args @(
    "monitor", "app-insights", "component", "show",
    "--app", $Name,
    "--resource-group", $ResourceGroup,
    "--query", "connectionString",
    "--output", "tsv"
  ) -Context "read Application Insights connection string for '$Name'"

  $connectionString = $result.Output.Trim()
  $Cache[$Name] = $connectionString
  return $connectionString
}

function Set-AppInsightsSettings {
  param(
    [string]$ResourceGroup,
    [string]$AppName,
    [string]$ConnectionString
  )

  if ([string]::IsNullOrWhiteSpace($ConnectionString)) {
    Write-Host "Application Insights settings not updated for $AppName (missing connection string)."
    return
  }

  $appInsightsSettings = @(
    "APPLICATIONINSIGHTS_CONNECTION_STRING=$ConnectionString"
  )

  $result = Invoke-AzCli -Args @(
    "webapp", "config", "appsettings", "set",
    "--resource-group", $ResourceGroup,
    "--name", $AppName,
    "--settings", $appInsightsSettings
  ) -Context "update Application Insights settings for $AppName" -AllowFailure
  if ($result.ExitCode -ne 0) {
    Write-Host "Warning: Failed to update Application Insights settings for $AppName. Continuing."
  } else {
    Write-Host "Application Insights settings updated for $AppName."
  }
}

function Normalize-SecretValue {
  param([object]$Value)

  if ($null -eq $Value) {
    return $null
  }

  if ($Value -is [bool]) {
    return $Value.ToString().ToLowerInvariant()
  }

  if ($Value -is [int] -or $Value -is [long] -or $Value -is [decimal] -or $Value -is [double]) {
    return [string]$Value
  }

  $text = [string]$Value
  if ([string]::IsNullOrWhiteSpace($text)) {
    return $null
  }

  return $text.Trim()
}

function Set-KeyVaultSecret {
  param(
    [string]$KeyVaultName,
    [string]$SecretName,
    [string]$SecretValue
  )

  $result = Invoke-AzCli -Args @(
    "keyvault", "secret", "set",
    "--vault-name", $KeyVaultName,
    "--name", $SecretName,
    "--value", $SecretValue,
    "--query", "id",
    "--output", "tsv"
  ) -Context "set Key Vault secret '$SecretName' in '$KeyVaultName'"

  $secretUri = $result.Output.Trim()
  if ([string]::IsNullOrWhiteSpace($secretUri)) {
    throw "Failed to resolve secret URI for '$SecretName' in '$KeyVaultName'."
  }

  return "@Microsoft.KeyVault(SecretUri=$secretUri)"
}

$resourceGroup = Resolve-Value $ResourceGroup $config "resourceGroup" $outputs "resourceGroup"
$messagingAppName = Resolve-Value $MessagingAppName $config "messagingAppName" $outputs "messagingAppName"
$messagingAppInsightsName = Resolve-Value $MessagingAppInsightsName $config "messagingAppInsightsName" $outputs "messagingAppInsightsName"
$keyVaultName = Resolve-Value $KeyVaultName $config "keyVaultName" $outputs "keyVaultName"

$smtpHost = Resolve-Value $SmtpHost $config "smtpHost" $outputs "smtpHost"
$smtpPort = Resolve-Value $SmtpPort $config "smtpPort" $outputs "smtpPort"
$smtpUseSsl = Resolve-Value $SmtpUseSsl $config "smtpUseSsl" $outputs "smtpUseSsl"
$smtpUserName = Resolve-Value $SmtpUserName $config "smtpUserName" $outputs "smtpUserName"
$smtpPassword = Resolve-Value $SmtpPassword $config "smtpPassword" $outputs "smtpPassword"
$smtpFromAddress = Resolve-Value $SmtpFromAddress $config "smtpFromAddress" $outputs "smtpFromAddress"
$smtpFromName = Resolve-Value $SmtpFromName $config "smtpFromName" $outputs "smtpFromName"
$smtpToAddress = Resolve-Value $SmtpToAddress $config "smtpToAddress" $outputs "smtpToAddress"

if ([string]::IsNullOrWhiteSpace($resourceGroup)) {
  throw "resourceGroup is required. Provide -ResourceGroup or ensure infra.outputs.json includes resourceGroup."
}
if ([string]::IsNullOrWhiteSpace($messagingAppName)) {
  throw "messagingAppName is required. Provide -MessagingAppName or ensure infra.outputs.json includes messagingAppName."
}
if ([string]::IsNullOrWhiteSpace($keyVaultName)) {
  throw "keyVaultName is required. Provide -KeyVaultName or ensure infra.outputs.json includes keyVaultName."
}

Ensure-KeyVaultSecretsOfficerRole -ResourceGroup $resourceGroup -KeyVaultName $keyVaultName -PrincipalObjectId $KeyVaultPrincipalObjectId

$smtpHostValue = Normalize-SecretValue $smtpHost
$smtpPortValue = Normalize-SecretValue $smtpPort
$smtpUseSslValue = Normalize-SecretValue $smtpUseSsl
$smtpUserNameValue = Normalize-SecretValue $smtpUserName
$smtpPasswordValue = Normalize-SecretValue $smtpPassword
$smtpFromAddressValue = Normalize-SecretValue $smtpFromAddress
$smtpFromNameValue = Normalize-SecretValue $smtpFromName
$smtpToAddressValue = Normalize-SecretValue $smtpToAddress

$missingSmtpValues = @()
if (-not $smtpHostValue) { $missingSmtpValues += "smtpHost" }
if (-not $smtpPortValue) { $missingSmtpValues += "smtpPort" }
if (-not $smtpUseSslValue) { $missingSmtpValues += "smtpUseSsl" }
if (-not $smtpUserNameValue) { $missingSmtpValues += "smtpUserName" }
if (-not $smtpPasswordValue) { $missingSmtpValues += "smtpPassword" }
if (-not $smtpFromAddressValue) { $missingSmtpValues += "smtpFromAddress" }
if (-not $smtpFromNameValue) { $missingSmtpValues += "smtpFromName" }
if (-not $smtpToAddressValue) { $missingSmtpValues += "smtpToAddress" }

if ($missingSmtpValues.Count -gt 0) {
  throw "Missing SMTP values for Key Vault: $($missingSmtpValues -join ', '). Provide them via deploy.settings.json or script parameters."
}

$publishRoot = Join-Path $repoRoot "artifacts"

if (Test-Path $publishRoot) {
  Remove-Item $publishRoot -Recurse -Force
}
New-Item -ItemType Directory -Path $publishRoot | Out-Null

function Publish-App {
  param(
    [string]$ProjectPath,
    [string]$OutputName
  )

  $outputPath = Join-Path $publishRoot $OutputName
  Write-Host "Publishing $ProjectPath"
  dotnet publish $ProjectPath -c $Configuration -o $outputPath | Out-Host
  if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed for $ProjectPath"
  }

  $zipPath = "$outputPath.zip"
  if (Test-Path $zipPath) {
    Remove-Item $zipPath -Force
  }

  Compress-Archive -Path (Join-Path $outputPath '*') -DestinationPath $zipPath
  return $zipPath
}

function Deploy-ZipWithRetry {
  param(
    [string]$ResourceGroup,
    [string]$AppName,
    [string]$ZipPath,
    [int]$TimeoutSeconds = 300,
    [int]$DelaySeconds = 10
  )

  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  $attempt = 0

  while ($true) {
    $remaining = [int]([Math]::Max(0, ($deadline - (Get-Date)).TotalSeconds))
    if ($remaining -le 0) {
      Write-Host "Deploy skipped for $AppName after $TimeoutSeconds seconds."
      return $false
    }

    $attempt += 1
    $result = Invoke-AzCommandWithTimeout -Args @(
      "webapp", "deploy",
      "--resource-group", $ResourceGroup,
      "--name", $AppName,
      "--src-path", $ZipPath,
      "--type", "zip"
    ) -TimeoutSeconds $remaining

    if ($result.TimedOut) {
      Write-Host "Deploy attempt $attempt timed out for $AppName."
    } elseif ($result.ExitCode -eq 0) {
      Write-Host "Deploy succeeded for $AppName."
      return $true
    }

    if (-not $result.TimedOut) {
      Write-Host "Deploy attempt $attempt failed for $AppName."
    }
    $outputLines = @()
    if (-not [string]::IsNullOrWhiteSpace($result.Output)) {
      $outputLines += $result.Output.TrimEnd()
    }
    if (-not [string]::IsNullOrWhiteSpace($result.Error)) {
      $outputLines += $result.Error.TrimEnd()
    }
    if ($outputLines.Count -gt 0) {
      Write-Host ($outputLines -join [Environment]::NewLine)
    }

    if ((Get-Date) -ge $deadline) {
      Write-Host "Deploy skipped for $AppName after $TimeoutSeconds seconds."
      return $false
    }

    Start-Sleep -Seconds $DelaySeconds
  }
}

Write-Step "Publishing API"
$apiZip = Publish-App (Join-Path $repoRoot "src\\CommunicationProfiler.Messaging.API\\CommunicationProfiler.Messaging.API.csproj") "api"

Write-Step "Deploying API"
Deploy-ZipWithRetry -ResourceGroup $resourceGroup -AppName $messagingAppName -ZipPath $apiZip | Out-Null

Write-Step "Updating SMTP secrets"
$smtpSecrets = @(
  @{ Name = "smtp-host"; Value = $smtpHostValue; AppSetting = "Smtp__Host" },
  @{ Name = "smtp-port"; Value = $smtpPortValue; AppSetting = "Smtp__Port" },
  @{ Name = "smtp-use-ssl"; Value = $smtpUseSslValue; AppSetting = "Smtp__UseSsl" },
  @{ Name = "smtp-user-name"; Value = $smtpUserNameValue; AppSetting = "Smtp__UserName" },
  @{ Name = "smtp-password"; Value = $smtpPasswordValue; AppSetting = "Smtp__Password" },
  @{ Name = "smtp-from-address"; Value = $smtpFromAddressValue; AppSetting = "Smtp__FromAddress" },
  @{ Name = "smtp-from-name"; Value = $smtpFromNameValue; AppSetting = "Smtp__FromName" },
  @{ Name = "smtp-to-address"; Value = $smtpToAddressValue; AppSetting = "Smtp__ToAddress" }
)

$smtpAppSettings = @()
foreach ($secret in $smtpSecrets) {
  $kvReference = Set-KeyVaultSecret -KeyVaultName $keyVaultName -SecretName $secret.Name -SecretValue $secret.Value
  $smtpAppSettings += "$($secret.AppSetting)=$kvReference"
}

Write-Step "Updating SMTP app settings"
$smtpSettingsResult = Invoke-AzCli -Args @(
  "webapp", "config", "appsettings", "set",
  "--resource-group", $resourceGroup,
  "--name", $messagingAppName,
  "--settings", $smtpAppSettings
) -Context "update SMTP app settings for $messagingAppName"
if ($smtpSettingsResult.ExitCode -ne 0) {
  throw "Failed to update SMTP app settings for $messagingAppName."
}

Write-Step "Updating Application Insights settings"
$aiConnectionCache = @{}
$messagingAiConnectionString = Get-AppInsightsConnectionString -Cache $aiConnectionCache -ResourceGroup $resourceGroup -Name $messagingAppInsightsName
if ($messagingAiConnectionString) {
  Set-AppInsightsSettings -ResourceGroup $resourceGroup -AppName $messagingAppName -ConnectionString $messagingAiConnectionString
} else {
  Write-Host "Application Insights settings not updated. Ensure messagingAppInsightsName is available in infra.outputs.json."
}

$messagingUrl = Get-OutputValue $outputs "messagingUrl"
if (-not $messagingUrl) {
  $messagingUrl = Build-AppServiceUrl $messagingAppName
}
$envMessagingUrl = Normalize-HttpUrl $messagingUrl
if ($envMessagingUrl) {
  Write-Step "Updating web environment file"
  $webEnvPath = Join-Path $repoRoot "..\\CommunicationProfiler.Web\\.env.local"
  Update-EnvFile -Path $webEnvPath -Updates @{
    "VITE_MESSAGING_API_BASE_URL" = $envMessagingUrl
  }
}

Write-Host "Deploy complete."
