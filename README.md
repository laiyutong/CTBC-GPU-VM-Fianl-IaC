# CTBC GPU VM（Terraform IaC）

以 Terraform 部署 Azure Linux GPU VM。Resource Group、VNet、Subnet 為預建資源，本專案僅引用既有網路並建立 VM 及相關選用資源。

詳細部署步驟請見 [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)。

## 專案結構

```
├── docs/
│   └── DEPLOYMENT.md          # 部署指南
├── environments/
│   └── deploy/                # Terraform root module
├── modules/
│   ├── vm-linux/              # Linux VM
│   └── gpu-extension/         # NVIDIA GPU Driver Extension（選用）
└── scripts/
    ├── verify-vm-deployment.sh
    └── verify-vm-deployment.ps1
```

## 快速開始

```bash
cd environments/deploy
cp terraform.tfvars.example terraform.tfvars
# 編輯 terraform.tfvars，填入實際環境值

terraform init
terraform plan
terraform apply
```

## 部署後驗證

`terraform apply` 完成且已 `az login` 後，在專案根目錄執行：

```bash
./scripts/verify-vm-deployment.sh
```

```powershell
.\scripts\verify-vm-deployment.ps1
```

腳本會自動讀取 `terraform.tfvars` 與 `terraform output`，檢查 VM 運行狀態、RHEL 映像與私人 IP。

## 注意事項

- 勿將 `terraform.tfvars` 提交至 Git（已列入 `.gitignore`）
- Azure 資源 Tag 不由本 stack 管理（各資源已設定 `ignore_changes = [tags]`）
- GPU 驅動擴充預設關閉，需於 VM 區塊設定 `enable_gpu_driver_extension = true`
