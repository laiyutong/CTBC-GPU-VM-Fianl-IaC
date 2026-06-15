<#
.SYNOPSIS
  以 Azure CLI 驗證 Terraform 部署的 Linux VM：運行狀態、RHEL 映像、私人 IP。

.DESCRIPTION
  使用方式（一行即可，無需參數）:
    在專案根目錄:  .\scripts\verify-vm-deployment.ps1
    在 scripts 目錄: .\verify-vm-deployment.ps1
    僅供 Windows PowerShell；macOS/Linux 請用 verify-vm-deployment.sh

  自動從 environments\deploy 讀取:
    - terraform.tfvars  → subscription_id
    - terraform output  → resource_group_name、linux_virtual_machine_names

  驗證項目（每台 VM）:
    1. Power State 為 running
    2. OS 映像為 RHEL（publisher RedHat / offer RHEL）
    3. VM SKU 為 Standard_NC40ads_H100_v5
    4. 已配置私人 IP

  前置條件: az login、terraform apply 已完成、terraform.tfvars 已設定
  結束碼: 0 = 全部通過，1 = 至少一台失敗
#>
#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

$ExpectedVmSku = 'Standard_NC40ads_H100_v5'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
$TerraformDir = Join-Path $ProjectRoot 'environments\deploy'
$TfvarsFile = Join-Path $TerraformDir 'terraform.tfvars'

function Write-Info([string]$Message) { Write-Host "[INFO] $Message" }
function Write-Pass([string]$Message) { Write-Host "[PASS] $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "[FAIL] $Message" -ForegroundColor Red }

function Assert-Command([string]$Name) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "找不到指令: $Name（請先安裝）"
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
        throw "Terraform 目錄不存在: $TerraformDir"
    }
    if (-not (Test-Path $TfvarsFile)) {
        throw "找不到 $TfvarsFile（請先 cp terraform.tfvars.example terraform.tfvars 並設定）"
    }

    Write-Info "讀取 terraform.tfvars（$TfvarsFile）"
    $subscriptionId = Read-TfvarsString -Key 'subscription_id' -FilePath $TfvarsFile
    if (-not $subscriptionId) {
        throw '無法從 terraform.tfvars 讀取 subscription_id'
    }
    if ($subscriptionId -like '*<*') {
        throw 'terraform.tfvars 的 subscription_id 仍為占位值，請先設定'
    }

    Write-Info "讀取 terraform output（$TerraformDir）"
    Push-Location $TerraformDir
    try {
        $namesJson = terraform output -json linux_virtual_machine_names 2>$null
        $rgJson = terraform output -json resource_group_name 2>$null
    }
    finally {
        Pop-Location
    }

    if (-not $namesJson) {
        throw '無法讀取 linux_virtual_machine_names（請先於 environments\deploy 執行 terraform apply）'
    }
    if (-not $rgJson) {
        throw '無法讀取 resource_group_name'
    }

    $namesMap = $namesJson | ConvertFrom-Json
    $vmNames = [System.Collections.Generic.List[string]]::new()
    foreach ($prop in $namesMap.PSObject.Properties) {
        foreach ($name in $prop.Value) {
            $vmNames.Add([string]$name)
        }
    }
    if ($vmNames.Count -eq 0) {
        throw 'terraform output 中沒有 VM 名稱'
    }

    $resourceGroup = $rgJson | ConvertFrom-Json
    if (-not $resourceGroup) {
        throw '無法從 terraform output 取得 resource_group_name'
    }

    Write-Info "訂閱: $subscriptionId"
    Write-Info "資源群組: $resourceGroup"
    Write-Info "VM 清單: $($vmNames -join ', ')"

    return @{
        SubscriptionId  = $subscriptionId
        ResourceGroup   = [string]$resourceGroup
        VmNames         = $vmNames.ToArray()
    }
}

function Ensure-AzLogin {
    param([string]$SubscriptionId)

    $account = az account show 2>$null | ConvertFrom-Json
    if (-not $account) {
        throw '尚未登入 Azure CLI，請先執行: az login'
    }
    az account set --subscription $SubscriptionId | Out-Null
}

function Invoke-AzJson {
    param([string[]]$AzArgs)
    $raw = & az @AzArgs 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
}

function Invoke-AzText {
    param([string[]]$AzArgs)
    $raw = (& az @AzArgs 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return $null }
    return $raw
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

Write-Info "開始驗證 $($ctx.VmNames.Count) 台 VM"

$failedCount = 0

foreach ($vm in $ctx.VmNames) {
    Write-Host ''
    Write-Info "檢查 VM: $vm"

    $vmExists = Invoke-AzJson @('vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm)
    if (-not $vmExists) {
        Write-Fail "${vm}: VM 不存在於資源群組 $($ctx.ResourceGroup)"
        $failedCount++
        continue
    }

    $powerState = Invoke-AzText @(
        'vm', 'get-instance-view', '-g', $ctx.ResourceGroup, '-n', $vm,
        '--query', "instanceView.statuses[?starts_with(code, 'PowerState/')].code | [0]",
        '-o', 'tsv'
    )

    $imageRef = Invoke-AzJson @(
        'vm', 'show', '-g', $ctx.ResourceGroup, '-n', $vm,
        '--query', 'storageProfile.imageReference',
        '-o', 'json'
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
        Write-Pass "${vm}: 運行狀態 = running"
    }
    else {
        $displayState = if ($powerState) { $powerState } else { '未知' }
        Write-Fail "${vm}: 運行狀態 = $displayState（預期 PowerState/running）"
        $vmFailed = $true
    }

    if (Test-RhelImage $imageRef) {
        Write-Pass "${vm}: OS 映像為 RHEL ($($imageRef.publisher) / $($imageRef.offer) / $($imageRef.sku))"
    }
    else {
        $img = if ($imageRef) { ($imageRef | ConvertTo-Json -Compress) } else { '{}' }
        Write-Fail "${vm}: OS 映像非 RHEL（$img）"
        $vmFailed = $true
    }

    if ($vmSize -eq $ExpectedVmSku) {
        Write-Pass "${vm}: VM SKU = $vmSize"
    }
    else {
        $displaySize = if ($vmSize) { $vmSize } else { '未知' }
        Write-Fail "${vm}: VM SKU = $displaySize（預期 $ExpectedVmSku）"
        $vmFailed = $true
    }

    if ($privateIp -match '^\d+\.\d+\.\d+\.\d+$') {
        Write-Pass "${vm}: 私人 IP = $privateIp"
    }
    else {
        $displayIp = if ($privateIp) { $privateIp } else { '空' }
        Write-Fail "${vm}: 未取得有效私人 IP（值: $displayIp）"
        $vmFailed = $true
    }

    if ($vmFailed) {
        $failedCount++
    }
}

Write-Host ''
if ($failedCount -eq 0) {
    Write-Pass "全部 $($ctx.VmNames.Count) 台 VM 驗證通過"
    exit 0
}

Write-Fail "$failedCount / $($ctx.VmNames.Count) 台 VM 驗證失敗"
exit 1
