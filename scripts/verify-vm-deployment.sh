#!/usr/bin/env bash
#
# Verify Terraform-deployed Linux VMs via Azure CLI.
#
# Usage (no parameters required):
#   From project root:  ./scripts/verify-vm-deployment.sh
#   From scripts dir:   ./verify-vm-deployment.sh
#   Use .sh on macOS/Linux; use .ps1 on Windows PowerShell
#
# Reads automatically from environments/deploy:
#   - terraform.tfvars  -> subscription_id
#   - terraform output  -> resource_group_name, linux_virtual_machine_names
#
# Checks per VM:
#   1. Power State is running
#   2. OS image is RHEL (publisher RedHat / offer contains RHEL)
#   3. VM SKU is Standard_NC40ads_H100_v5
#   4. Private IP is configured
#
# Prerequisites: az login, terraform apply completed, terraform.tfvars configured
# Exit code: 0 = all passed, 1 = at least one failed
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
  command -v "$1" >/dev/null 2>&1 || die "Command not found: $1"
}

# Read a simple quoted string from terraform.tfvars (key = "value")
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

# Parse VM names from terraform output (HCL text; values start with vm-)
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
  [[ -d "$TERRAFORM_DIR" ]] || die "Terraform directory not found: $TERRAFORM_DIR"
  [[ -f "$TFVARS_FILE" ]] || die "terraform.tfvars not found: $TFVARS_FILE (copy from terraform.tfvars.example first)"

  log_info "Reading terraform.tfvars ($TFVARS_FILE)"
  SUBSCRIPTION_ID="$(read_tfvars_string subscription_id "$TFVARS_FILE")" \
    || die "Cannot read subscription_id from terraform.tfvars"
  [[ "$SUBSCRIPTION_ID" != *"<"* ]] || die "subscription_id in terraform.tfvars is still a placeholder"

  log_info "Reading terraform output ($TERRAFORM_DIR)"
  RESOURCE_GROUP="$(cd "$TERRAFORM_DIR" && terraform output -raw resource_group_name 2>/dev/null)" \
    || die "Cannot read resource_group_name (run terraform apply in environments/deploy first)"
  [[ -n "$RESOURCE_GROUP" ]] || die "Cannot read resource_group_name from terraform output"

  parse_vm_names_from_terraform_output \
    || die "Cannot read linux_virtual_machine_names (run terraform apply in environments/deploy first)"
  [[ ${#VM_NAMES[@]} -gt 0 ]] || die "No VM names in terraform output"

  log_info "Subscription: $SUBSCRIPTION_ID"
  log_info "Resource group: $RESOURCE_GROUP"
  log_info "VMs: ${VM_NAMES[*]}"
}

ensure_az_login() {
  if ! az account show >/dev/null 2>&1; then
    die "Not logged in to Azure CLI. Run: az login"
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
  log_info "Checking VM: $vm_name"

  if ! az vm show -g "$RESOURCE_GROUP" -n "$vm_name" >/dev/null 2>&1; then
    log_fail "$vm_name: VM not found in resource group $RESOURCE_GROUP"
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
    log_pass "$vm_name: power state = running"
  else
    log_fail "$vm_name: power state = ${power_state:-unknown} (expected PowerState/running)"
    failed=1
  fi

  if is_rhel_image "$publisher" "$offer"; then
    log_pass "$vm_name: OS image is RHEL ($publisher / $offer / $image_sku)"
  else
    log_fail "$vm_name: OS image is not RHEL (publisher=$publisher, offer=$offer, sku=$image_sku)"
    failed=1
  fi

  if [[ "$vm_size" == "$EXPECTED_VM_SKU" ]]; then
    log_pass "$vm_name: VM SKU = $vm_size"
  else
    log_fail "$vm_name: VM SKU = ${vm_size:-unknown} (expected $EXPECTED_VM_SKU)"
    failed=1
  fi

  if [[ -n "$private_ip" && "$private_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    log_pass "$vm_name: private IP = $private_ip"
  else
    log_fail "$vm_name: invalid private IP (value: ${private_ip:-empty})"
    failed=1
  fi

  return "$failed"
}

main() {
  require_cmd az
  load_deploy_context
  ensure_az_login

  log_info "Verifying ${#VM_NAMES[@]} VM(s)"

  local total_failed=0 vm
  for vm in "${VM_NAMES[@]}"; do
    if ! check_vm "$vm"; then
      total_failed=$((total_failed + 1))
    fi
  done

  echo ""
  if [[ "$total_failed" -eq 0 ]]; then
    log_pass "All ${#VM_NAMES[@]} VM(s) passed verification"
    exit 0
  fi

  log_fail "${total_failed} / ${#VM_NAMES[@]} VM(s) failed verification"
  exit 1
}

main "$@"
