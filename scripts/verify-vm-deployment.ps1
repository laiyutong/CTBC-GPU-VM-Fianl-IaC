<#
.SYNOPSIS
  Verify Terraform-deployed Linux VMs via Azure CLI.

.DESCRIPTION
  Usage (no parameters required):
    From project root:  .\scripts\verify-vm-deployment.ps1
    From scripts dir:   .\verify-vm-deployment.ps1

  Reads automatically from environments\deploy:
    - terraform.tfvars  -> subscription_id
    - terraform output  -> resource_group_name, linux_virtual_machine_names

  Checks per VM:
    1. Power State is running
    2. OS image is RHEL (publisher RedHat / offer contains RHEL)
    3. VM SKU is Standard_NC40ads_H100_v5
    4. Private IP is configured

  Prerequisites: az login, terraform apply completed, terraform.tfvars configured
  Exit code: 0 = all passed, 1 = at least one failed

  If blocked by execution policy, run once:
    Unblock-File .\scripts\verify-vm-deployment.ps1
#>
#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# Azure CLI on Windows may write encoding warnings to stderr; avoid treating them as errors.
$env:AZURE_CORE_ONLY_SHOW_ERRORS = 'true'
$env:PYTHONIOENCODING = 'utf-8'
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {
    # Ignore if console encoding cannot be changed.
}

$ExpectedVmSku = 'Standard_NC40ads_H100_v5'
$PowerStateQuery = 'instanceView.statuses[?starts_with(code, ''PowerState/'')].code | [0]'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
$TerraformDir = Join-Path $ProjectRoot 'environments\deploy'
$TfvarsFile = Join-Path $TerraformDir 'terraform.tfvars'

function Write-Info([string]$Message) { Write-Host "[INFO] $Message" }
function Write-Pass([string]$Message) { Write-Host "[PASS] $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "[FAIL] $Message" -ForegroundColor Red }

function Assert-Command([string]$Name) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Command not found: $Name"
    }
}

function Read-TfvarsString {
    param(
        [string]$Key,
        [string]$FilePath
    )
    $line = Select-String -Path $FilePath -Pattern "^\s*$Key\s*=" |
        Where-Object { $_.Line -notmatch '^\s*#' } |
        Select-Object -First 1
    if (-not $line) { return $null }
    if ($line.Line -match '=\s*"([^"]*)"') {
        return $Matches[1]
    }
    return $null
}

function Get-DeployContext {
    Assert-Command terraform

    if (-not (Test-Path $TerraformDir)) {
        throw "Terraform directory not found: $TerraformDir"
    }
    if (-not (Test-Path $TfvarsFile)) {
        throw "terraform.tfvars not found: $TfvarsFile (copy from terraform.tfvars.example first)"
    }

    Write-Info "Reading terraform.tfvars ($TfvarsFile)"
    $subscriptionId = Read-TfvarsString -Key 'subscription_id' -FilePath $TfvarsFile
    if (-not $subscriptionId) {
        throw 'Cannot read subscription_id from terraform.tfvars'
    }
    if ($subscriptionId -like '*<*') {
        throw 'subscription_id in terraform.tfvars is still a placeholder'
    }

    Write-Info "Reading terraform output ($TerraformDir)"
    Push-Location $TerraformDir
    try {
        $namesJson = terraform output -json linux_virtual_machine_names 2>$null
        $rgJson = terraform output -json resource_group_name 2>$null
    }
    finally {
        Pop-Location
    }

    if (-not $namesJson) {
        throw 'Cannot read linux_virtual_machine_names (run terraform apply in environments\deploy first)'
    }
    if (-not $rgJson) {
        throw 'Cannot read resource_group_name'
    }

    $namesMap = $namesJson | ConvertFrom-Json
    $vmNames = [System.Collections.Generic.List[string]]::new()
    foreach ($prop in $namesMap.PSObject.Properties) {
        foreach ($name in $prop.Value) {
            $vmNames.Add([string]$name)
        }
    }
    if ($vmNames.Count -eq 0) {
        throw 'No VM names in terraform output'
    }

    $resourceGroup = $rgJson | ConvertFrom-Json
    if (-not $resourceGroup) {
        throw 'Cannot read resource_group_name from terraform output'
    }

    Write-Info "Subscription: $subscriptionId"
    Write-Info "Resource group: $resourceGroup"
    Write-Info "VMs: $($vmNames -join ', ')"

    return @{
        SubscriptionId = $subscriptionId
        ResourceGroup  = [string]$resourceGroup
        VmNames        = $vmNames.ToArray()
    }
}

function Invoke-AzCliRaw {
    param([string[]]$AzArgs)

    $cliArgs = $AzArgs + @('--only-show-errors')
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try {
        $output = & az @cliArgs 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        return $null
    }

    if ($null -eq $output) {
        return ''
    }

    $text = ($output | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            [string]$_.Exception.Message
        }
        else {
            [string]$_
        }
    }) -join [Environment]::NewLine

    return $text.Trim()
}

function Ensure-AzLogin {
    param([string]$SubscriptionId)

    $accountJson = Invoke-AzCliRaw @('account', 'show', '-o', 'json')
    if ([string]::IsNullOrWhiteSpace($accountJson)) {
        throw 'Not logged in to Azure CLI. Run: az login'
    }

    $account = $accountJson | ConvertFrom-Json
    if (-not $account) {
        throw 'Not logged in to Azure CLI. Run: az login'
    }

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try {
        & az account set --subscription $SubscriptionId --only-show-errors 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to set subscription: $SubscriptionId"
        }
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
}

function Invoke-AzJson {
    param([string[]]$AzArgs)
    $raw = Invoke-AzCliRaw @($AzArgs + @('-o', 'json'))
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
}

function Invoke-AzText {
    param([string[]]$AzArgs)
    $hasOutputFormat = $false
    foreach ($arg in $AzArgs) {
        if ($arg -eq '-o' -or $arg -eq '--output') {
            $hasOutputFormat = $true
            break
        }
    }
    if ($hasOutputFormat) {
        return Invoke-AzCliRaw $AzArgs
    }
    return Invoke-AzCliRaw @($AzArgs + @('-o', 'tsv'))
}

function Test-RhelImage {
    param($ImageRef)
    if (-not $ImageRef) { return $false }
    $publisher = [string]$ImageRef.publisher
    $offer = [string]$ImageRef.offer
    return (
        $publisher.ToLowerInvariant() -eq 'redhat' -and
        $offer.ToLowerInvariant().Contains('rhel')
    )
}

Assert-Command az

$ctx = Get-DeployContext
Ensure-AzLogin -SubscriptionId $ctx.SubscriptionId

Write-Info "Verifying $($ctx.VmNames.Count) VM(s)"

$failedCount = 0

foreach ($vm in $ctx.VmNames) {
    Write-Host ''
    Write-Info "Checking VM: $vm"

    $vmExists = Invoke-AzJson @('vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm)
    if (-not $vmExists) {
        Write-Fail "${vm}: VM not found in resource group $($ctx.ResourceGroup)"
        $failedCount++
        continue
    }

    $powerState = Invoke-AzText @(
        'vm', 'get-instance-view', '-g', $ctx.ResourceGroup, '-n', $vm,
        '--query', $PowerStateQuery,
        '-o', 'tsv'
    )

    $imageRef = Invoke-AzJson @(
        'vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm,
        '--query', 'storageProfile.imageReference'
    )

    $privateIp = Invoke-AzText @(
        'vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm, '-d',
        '--query', 'privateIps',
        '-o', 'tsv'
    )

    $vmSize = Invoke-AzText @(
        'vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm,
        '--query', 'hardwareProfile.vmSize',
        '-o', 'tsv'
    )

    $vmFailed = $false

    if ($powerState -eq 'PowerState/running') {
        Write-Pass "${vm}: power state = running"
    }
    else {
        $displayState = if ($powerState) { $powerState } else { 'unknown' }
        Write-Fail "${vm}: power state = $displayState (expected PowerState/running)"
        $vmFailed = $true
    }

    if (Test-RhelImage $imageRef) {
        Write-Pass "${vm}: OS image is RHEL ($($imageRef.publisher) / $($imageRef.offer) / $($imageRef.sku))"
    }
    else {
        $img = if ($imageRef) { ($imageRef | ConvertTo-Json -Compress) } else { '{}' }
        Write-Fail "${vm}: OS image is not RHEL ($img)"
        $vmFailed = $true
    }

    if ($vmSize -eq $ExpectedVmSku) {
        Write-Pass "${vm}: VM SKU = $vmSize"
    }
    else {
        $displaySize = if ($vmSize) { $vmSize } else { 'unknown' }
        Write-Fail "${vm}: VM SKU = $displaySize (expected $ExpectedVmSku)"
        $vmFailed = $true
    }

    if ($privateIp -match '^\d+\.\d+\.\d+\.\d+$') {
        Write-Pass "${vm}: private IP = $privateIp"
    }
    else {
        $displayIp = if ($privateIp) { $privateIp } else { 'empty' }
        Write-Fail "${vm}: invalid private IP (value: $displayIp)"
        $vmFailed = $true
    }

    if ($vmFailed) {
        $failedCount++
    }
}

Write-Host ''
if ($failedCount -eq 0) {
    Write-Pass "All $($ctx.VmNames.Count) VM(s) passed verification"
    exit 0
}

Write-Fail "$failedCount / $($ctx.VmNames.Count) VM(s) failed verification"
exit 1
