#!/usr/bin/env bash
#
# 以 Azure CLI 驗證 Terraform 部署的 Linux VM：運行狀態、RHEL 映像、私人 IP。
#
# 使用方式（一行即可，無需參數）:
#   在專案根目錄:  ./scripts/verify-vm-deployment.sh
#   在 scripts 目錄: ./verify-vm-deployment.sh
#   macOS/Linux 請用 .sh；.ps1 僅供 Windows PowerShell
#
# 自動從 environments/deploy 讀取:
#   - terraform.tfvars  → subscription_id
#   - terraform output  → resource_group_name、linux_virtual_machine_names
#
# 驗證項目（每台 VM）:
#   1. Power State 為 running
#   2. OS 映像為 RHEL（publisher RedHat / offer RHEL）
#   3. VM SKU 為 Standard_NC40ads_H100_v5
#   4. 已配置私人 IP
#
# 前置條件: az login、terraform apply 已完成、terraform.tfvars 已設定
# 結束碼: 0 = 全部通過，1 = 至少一台失敗
#
set -euo pipefail

EXPECTED_VM_SKU="Standard_NC40ads_H100_v5"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TERRAFORM_DIR="${PROJECT_ROOT}/environments/deploy"
TFVARS_FILE="${TERRAFORM_DIR}/terraform.tfvars"

RESOURCE_GROUP=""
SUBSCRIPTION_ID=""
VM_NAMES=()

log_info() { printf '[INFO] %s\n' "$*"; }
log_pass() { printf '[PASS] %s\n' "$*"; }
log_fail() { printf '[FAIL] %s\n' "$*" >&2; }

die() {
  log_fail "$*"
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "找不到指令: ${1}（請先安裝）"
}

# 從 terraform.tfvars 讀取簡單字串變數（key = "value"）
read_tfvars_string() {
  local key="$1"
  local file="$2"
  local line value
  line="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$file" | grep -v '^[[:space:]]*#' | head -1 || true)"
  [[ -n "$line" ]] || return 1
  value="$(echo "$line" | sed -E 's/^[^=]*=[[:space:]]*"([^"]*)".*/\1/')"
  [[ -n "$value" && "$value" != "$line" ]] || return 1
  printf '%s' "$value"
}

# 從 terraform output（HCL 文字格式）解析 VM 名稱（值以 vm- 開頭）
parse_vm_names_from_terraform_output() {
  local line name
  VM_NAMES=()
  while IFS= read -r line; do
    if [[ "$line" =~ \"(vm-[^\"]+)\" ]]; then
      name="${BASH_REMATCH[1]}"
      VM_NAMES+=("$name")
    fi
  done < <(cd "$TERRAFORM_DIR" && terraform output linux_virtual_machine_names 2>/dev/null)
}

load_deploy_context() {
  require_cmd terraform
  [[ -d "$TERRAFORM_DIR" ]] || die "Terraform 目錄不存在: $TERRAFORM_DIR"
  [[ -f "$TFVARS_FILE" ]] || die "找不到 ${TFVARS_FILE}（請先 cp terraform.tfvars.example terraform.tfvars 並設定）"

  log_info "讀取 terraform.tfvars（${TFVARS_FILE}）"
  SUBSCRIPTION_ID="$(read_tfvars_string subscription_id "$TFVARS_FILE")" \
    || die "無法從 terraform.tfvars 讀取 subscription_id"
  [[ "$SUBSCRIPTION_ID" != *"<"* ]] || die "terraform.tfvars 的 subscription_id 仍為占位值，請先設定"

  log_info "讀取 terraform output（${TERRAFORM_DIR}）"
  RESOURCE_GROUP="$(cd "$TERRAFORM_DIR" && terraform output -raw resource_group_name 2>/dev/null)" \
    || die "無法讀取 resource_group_name（請先於 environments/deploy 執行 terraform apply）"
  [[ -n "$RESOURCE_GROUP" ]] || die "無法從 terraform output 取得 resource_group_name"

  parse_vm_names_from_terraform_output \
    || die "無法讀取 linux_virtual_machine_names（請先於 environments/deploy 執行 terraform apply）"
  [[ ${#VM_NAMES[@]} -gt 0 ]] || die "terraform output 中沒有 VM 名稱"

  log_info "訂閱: $SUBSCRIPTION_ID"
  log_info "資源群組: $RESOURCE_GROUP"
  log_info "VM 清單: ${VM_NAMES[*]}"
}

ensure_az_login() {
  if ! az account show >/dev/null 2>&1; then
    die "尚未登入 Azure CLI，請先執行: az login"
  fi
  az account set --subscription "$SUBSCRIPTION_ID" >/dev/null
}

is_rhel_image() {
  local publisher offer
  publisher="$(echo "$1" | tr '[:upper:]' '[:lower:]')"
  offer="$(echo "$2" | tr '[:upper:]' '[:lower:]')"
  [[ "$publisher" == "redhat" && "$offer" == *"rhel"* ]]
}

check_vm() {
  local vm_name="$1"
  local failed=0

  echo ""
  log_info "檢查 VM: $vm_name"

  if ! az vm show -g "$RESOURCE_GROUP" -n "$vm_name" >/dev/null 2>&1; then
    log_fail "$vm_name: VM 不存在於資源群組 $RESOURCE_GROUP"
    return 1
  fi

  local power_state publisher offer image_sku vm_size private_ip
  power_state="$(az vm get-instance-view -g "$RESOURCE_GROUP" -n "$vm_name" \
    --query "instanceView.statuses[?starts_with(code, 'PowerState/')].code | [0]" -o tsv 2>/dev/null || true)"
  publisher="$(az vm show -g "$RESOURCE_GROUP" -n "$vm_name" \
    --query "storageProfile.imageReference.publisher" -o tsv 2>/dev/null || true)"
  offer="$(az vm show -g "$RESOURCE_GROUP" -n "$vm_name" \
    --query "storageProfile.imageReference.offer" -o tsv 2>/dev/null || true)"
  image_sku="$(az vm show -g "$RESOURCE_GROUP" -n "$vm_name" \
    --query "storageProfile.imageReference.sku" -o tsv 2>/dev/null || true)"
  vm_size="$(az vm show -g "$RESOURCE_GROUP" -n "$vm_name" \
    --query "hardwareProfile.vmSize" -o tsv 2>/dev/null || true)"
  private_ip="$(az vm show -g "$RESOURCE_GROUP" -n "$vm_name" -d \
    --query "privateIps" -o tsv 2>/dev/null || true)"

  if [[ "$power_state" == "PowerState/running" ]]; then
    log_pass "$vm_name: 運行狀態 = running"
  else
    log_fail "$vm_name: 運行狀態 = ${power_state:-未知}（預期 PowerState/running）"
    failed=1
  fi

  if is_rhel_image "$publisher" "$offer"; then
    log_pass "$vm_name: OS 映像為 RHEL ($publisher / $offer / $image_sku)"
  else
    log_fail "$vm_name: OS 映像非 RHEL（publisher=$publisher, offer=$offer, sku=$image_sku）"
    failed=1
  fi

  if [[ "$vm_size" == "$EXPECTED_VM_SKU" ]]; then
    log_pass "$vm_name: VM SKU = $vm_size"
  else
    log_fail "$vm_name: VM SKU = ${vm_size:-未知}（預期 ${EXPECTED_VM_SKU}）"
    failed=1
  fi

  if [[ -n "$private_ip" && "$private_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    log_pass "$vm_name: 私人 IP = $private_ip"
  else
    log_fail "$vm_name: 未取得有效私人 IP（值: ${private_ip:-空}）"
    failed=1
  fi

  return "$failed"
}

main() {
  require_cmd az
  load_deploy_context
  ensure_az_login

  log_info "開始驗證 ${#VM_NAMES[@]} 台 VM"

  local total_failed=0 vm
  for vm in "${VM_NAMES[@]}"; do
    if ! check_vm "$vm"; then
      total_failed=$((total_failed + 1))
    fi
  done

  echo ""
  if [[ "$total_failed" -eq 0 ]]; then
    log_pass "全部 ${#VM_NAMES[@]} 台 VM 驗證通過"
    exit 0
  fi

  log_fail "${total_failed} / ${#VM_NAMES[@]} 台 VM 驗證失敗"
  exit 1
}

main "$@"
