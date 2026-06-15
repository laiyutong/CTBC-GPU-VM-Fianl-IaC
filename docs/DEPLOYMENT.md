# 部署指南

本文件說明如何以 Terraform 部署 Azure Linux GPU VM。

## 前置需求

### 工具與版本

| 項目 | 要求 |
| --- | --- |
| Terraform | `>= 1.14.0` |
| Azure Provider (`azurerm`) | `4.64.0` |
| Random Provider | `3.6.2` |
| Azure CLI | 建議安裝，用於登入與部署後驗證 |

### Azure 權限

執行者須對目標資源群組具備建立與管理下列資源的權限：

- Virtual Machine、Network Interface、Public IP（若啟用）
- Managed Disk、Storage Account（若啟用開機診斷）
- Recovery Services Vault（若啟用備份）
- VM Extension（若啟用 GPU 驅動擴充）

### 既有基礎設施（須預先建立）

本 stack **不會**建立下列資源，僅以 `data` 引用：

- Resource Group（VM 部署目標）
- Virtual Network、Subnet
- NSG、路由、防火牆（本專案不包含，須由網路團隊另行設定）

> **注意**：`location` 須與 Subnet 所在 Region 一致，否則 NIC 無法連接 Subnet。

---

## 部署流程

### 1. 登入 Azure

```bash
az login
az account set --subscription "<YOUR-SUBSCRIPTION-ID>"
```

跨訂閱引用 VNet 時，確認對 VNet 訂閱亦有讀取權限。

### 2. 準備變數檔

```bash
cd environments/deploy
cp terraform.tfvars.example terraform.tfvars
```

編輯 `terraform.tfvars`，將所有 `<...>` 占位值改為實際環境值。

### 3. 必填變數

#### 根層級

| 變數 | 說明 |
| --- | --- |
| `subscription_id` | VM 等資源所在 Azure 訂閱 GUID |
| `vnet_subscription_id` | VNet／Subnet 所在訂閱；與 VM 同訂閱時可省略 |
| `existing_resource_group_name` | VM 部署目標 RG（須已存在） |
| `existing_vnet_resource_group` | VNet 所在 RG |
| `existing_vnet_name` | 既有 VNet 名稱 |
| `existing_subnet_name` | NIC 連接的 Subnet |
| `location` | 資源 Region（例如 `japaneast`），須與 Subnet 一致 |

#### 每組 VM（`linux_vms` 區塊內）

| 變數 | 說明 |
| --- | --- |
| `vm_name` | VM 名稱；`vm_count > 1` 時自動加後綴 `-01`、`-02`… |
| `vm_size` | GPU SKU（例如 `Standard_NC40ads_H100_v5`） |

### 4. 初始化與部署

```bash
terraform init
terraform plan
terraform apply
```

建議先執行 `plan` 確認將建立的資源無誤，再執行 `apply`。

### 5. 取得部署結果

```bash
# VM 名稱
terraform output linux_virtual_machine_names

# 私人 IP
terraform output linux_network_interface_private_ips

# Public IP（若啟用）
terraform output linux_public_ip_addresses

# admin 密碼（sensitive）
terraform output linux_vm_admin_passwords

# op 帳號密碼（sensitive）
terraform output linux_vm_op_passwords
```

> 查詢密碼時使用一般 `terraform output` 即可；避免使用 `-json`，否則 `<`、`>` 等字元會被轉義。

---

## VM 清單設定

### 多台相同規格

在同一組 `{ }` 內設定 `vm_count`：

```hcl
linux_vms = {
  gpu-linux = {
    vm_count = 3
    vm_name  = "gpu-training"
    vm_size  = "Standard_NC40ads_H100_v5"
    # ...
  }
}
```

產生 VM 名稱：`gpu-training-01`、`gpu-training-02`、`gpu-training-03`。

### 多台不同規格

複製整段 `{ }`，左側 key 改名並調整區塊內參數：

```hcl
linux_vms = {
  gpu-training = {
    vm_name = "gpu-training"
    vm_size = "Standard_NC40ads_H100_v5"
    # ...
  }
  gpu-inference = {
    vm_name = "gpu-inference"
    vm_size = "Standard_NV6ads_A10_v5"
    # ...
  }
}
```

---

## 選用功能

未在 `terraform.tfvars` 設定的欄位會使用 `variables.tf` 的預設值。完整註解範例見 `terraform.tfvars.example` 末尾「選用設定參考」。

### GPU 驅動擴充（預設關閉）

`enable_gpu_driver_extension` 預設為 `false`，不會安裝 NVIDIA GPU VM Extension。

若要啟用，於對應 VM 區塊內加入：

```hcl
enable_gpu_driver_extension = true
```

啟用後，擴充會在 cloud-init 完成後再安裝驅動（`wait_for_cloud_init = true`）。

### 網路

| 變數 | 預設值 | 說明 |
| --- | --- | --- |
| `public_ip_enabled` | `false` | 是否建立 Public IP |
| `accelerated_networking` | `true` | 加速網路 |
| `private_ip_allocation` | `Dynamic` | 私人 IP 配置方式 |

### 帳號與登入

| 變數 | 預設值 | 說明 |
| --- | --- | --- |
| `admin_username` | `azureuser` | 管理員帳號 |
| `generate_admin_password` | `true` | 隨機產生 admin 密碼 |
| `op_username` | `op` | cloud-init 建立的本機帳號 |
| `generate_op_password` | `true` | 隨機產生 op 密碼 |

Linux VM 僅支援密碼登入。連線範例：

```bash
ssh azureuser@<IP>
ssh op@<IP>
```

### 開機診斷

根層 `boot_diagnostics_storage_mode`：

- `per_vm_stack`（預設）：每組 VM 各自建立 Storage Account
- `shared`：全環境共用一個 Storage Account

啟用方式：於 VM 區塊設 `boot_diagnostics_enabled = true`，並依模式設定對應的 Storage Account 名稱。

### 備份

根層 `backup_recovery_vault_mode`：

- `per_vm_stack`（預設）：每組 VM 各自建立 RSV 與備份原則
- `shared`：全環境共用一個 RSV 與備份原則

啟用方式：於 VM 區塊設 `backup_enabled = true` 並指定 `recovery_vault_name`。

---

## 部署後驗證

### 一鍵測試腳本（建議）

`terraform apply` 完成且已 `az login` 後，執行一行指令即可驗證所有 VM：

```bash
# 在專案根目錄
./scripts/verify-vm-deployment.sh

# 或在 scripts 目錄
./verify-vm-deployment.sh
```

```powershell
# Windows PowerShell（在專案根目錄）
.\scripts\verify-vm-deployment.ps1

# 或在 scripts 目錄
.\verify-vm-deployment.ps1

# 若出現 Security warning（從網路下載的 zip），先執行：
Unblock-File .\scripts\verify-vm-deployment.ps1
```

腳本會自動從 `environments/deploy` 讀取：

| 來源 | 欄位 |
| --- | --- |
| `terraform.tfvars` | `subscription_id` |
| `terraform output` | `resource_group_name`、`linux_virtual_machine_names` |

每台 VM 檢查項目：

1. Power State 為 `running`
2. OS 映像為 RHEL（`publisher = RedHat`、`offer` 含 `RHEL`）
3. VM SKU 為 `Standard_NC40ads_H100_v5`
4. 已配置有效私人 IP

結束碼：`0` 全部通過，`1` 至少一台失敗。

> macOS／Linux 請用 `.sh`；`.ps1` 僅供 Windows PowerShell。

---

## 更新與銷毀

### 變更 VM 設定

修改 `terraform.tfvars` 後執行：

```bash
terraform plan
terraform apply
```

部分變更（如 VM Size）可能導致 VM 重建。

### 銷毀資源

```bash
terraform destroy
```

---

## 機敏資訊

- **勿**將 `terraform.tfvars` 提交至 Git（已列入 `.gitignore`）
- 密碼由 Terraform 隨機產生時，僅能透過 `terraform output` 取得；請妥善保存
