output "resource_group_name" {
  description = "VM 部署目標 Resource Group。"
  value       = data.azurerm_resource_group.main.name
}

output "deployment_location" {
  description = "本 stack 指定之 Azure Region（tfvars 變數 location）。"
  value       = var.location
}

output "resource_group_metadata_location" {
  description = "既有 VM Resource Group 在 Azure 上的 metadata location（僅供對照；資源實際 region 以 deployment_location 為準）。"
  value       = data.azurerm_resource_group.main.location
}

output "subnet_id" {
  description = "使用的 Subnet 資源 ID。"
  value       = data.azurerm_subnet.main.id
}

output "shared_boot_diagnostics_storage_account_name" {
  description = "共用開機診斷 Storage Account 名稱（boot_diagnostics_storage_mode = shared 且至少一組 VM 啟用開機診斷時）。"
  value       = length(azurerm_storage_account.shared_boot_diagnostics) > 0 ? azurerm_storage_account.shared_boot_diagnostics[0].name : null
}

output "shared_boot_diagnostics_blob_endpoint" {
  description = "共用開機診斷 Blob 端點（同上條件）。"
  value       = local.shared_boot_diagnostics_blob_endpoint
}

output "shared_recovery_vault_name" {
  description = "共用備份 RSV 名稱（backup_recovery_vault_mode = shared 且至少一組 VM 使用共用備份時）。"
  value       = length(azurerm_recovery_services_vault.shared_backup) > 0 ? azurerm_recovery_services_vault.shared_backup[0].name : null
}

output "shared_backup_policy_id" {
  description = "共用 RSV 內預設 VM 備份原則資源 ID（同上條件）。"
  value       = local.shared_backup_policy_id
}

output "linux_virtual_machine_ids" {
  description = "Linux VM 資源 ID（依部署 key 分組）。"
  value       = { for key, mod in module.linux : key => mod.virtual_machine_ids }
}

output "linux_virtual_machine_names" {
  description = "Linux VM 名稱（依部署 key 分組）。"
  value       = { for key, mod in module.linux : key => mod.virtual_machine_names }
}

output "linux_network_interface_private_ips" {
  description = "Linux NIC 私人 IP。"
  value       = { for key, mod in module.linux : key => mod.network_interface_private_ips }
}

output "linux_public_ip_addresses" {
  description = "Linux Public IP 位址。"
  value       = { for key, mod in module.linux : key => mod.public_ip_addresses }
}

output "linux_vm_admin_passwords" {
  description = "Linux VM admin 本機密碼（key 為 VM 名稱）。"
  sensitive   = true
  value       = { for key, mod in module.linux : key => mod.vm_admin_passwords }
}

output "linux_vm_op_passwords" {
  description = "Linux VM op 本機密碼（cloud-init 建立）。"
  sensitive   = true
  value       = { for key, mod in module.linux : key => mod.vm_op_passwords }
}

output "linux_vm_op_usernames" {
  description = "Linux VM op 本機帳號。"
  value       = { for key, mod in module.linux : key => mod.vm_op_usernames }
}

output "linux_recovery_vault_names" {
  description = "Linux 備份 Recovery Services Vault 名稱（依部署 key）。"
  value       = { for key, mod in module.linux : key => mod.recovery_vault_name }
}

output "linux_backup_policy_ids" {
  description = "Linux VM 備份原則資源 ID（依部署 key）。"
  value       = { for key, mod in module.linux : key => mod.backup_policy_id }
}
