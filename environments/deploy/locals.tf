locals {
  shared_recovery_vault_rg_effective = coalesce(var.shared_recovery_vault_resource_group, data.azurerm_resource_group.main.name)

  shared_recovery_vault_name_effective = trimspace(var.shared_recovery_vault_name) != "" ? trimspace(var.shared_recovery_vault_name) : format("ctbc-shared-vm-rsv-%02d", var.shared_recovery_vault_sequence)

  shared_backup_policy_name_effective = (
    trimspace(var.shared_backup_policy_name) != "" ? trimspace(var.shared_backup_policy_name) : "${local.shared_recovery_vault_name_effective}-vm-policy"
  )

  root_backup_policy_id_effective = (
    var.backup_policy_id != null && length(trimspace(var.backup_policy_id)) > 0 ? trimspace(var.backup_policy_id) : null
  )

  linux_vm_backup_policy_id_trimmed = {
    for key, cfg in var.linux_vms : key => (
      try(cfg.backup_policy_id, null) == null ? "" : trimspace(cfg.backup_policy_id)
    )
  }

  linux_uses_shared_backup_rsv = {
    for key, cfg in var.linux_vms : key => (
      cfg.backup_enabled &&
      var.backup_recovery_vault_mode == "shared" &&
      length(local.linux_vm_backup_policy_id_trimmed[key]) == 0 &&
      local.root_backup_policy_id_effective == null
    )
  }

  any_shared_backup_enabled = (
    length([for k, cfg in var.linux_vms : k if local.linux_uses_shared_backup_rsv[k]]) > 0
  )

  shared_backup_policy_id_candidates = flatten(azurerm_backup_policy_vm.shared_backup[*].id)
  shared_backup_policy_id = (
    length(local.shared_backup_policy_id_candidates) > 0 ? local.shared_backup_policy_id_candidates[0] : null
  )

  linux_per_stack_backup_policy_id = {
    for key, cfg in var.linux_vms : key => (
      length(local.linux_vm_backup_policy_id_trimmed[key]) > 0 ? local.linux_vm_backup_policy_id_trimmed[key] : local.root_backup_policy_id_effective
    )
  }

  linux_backup_policy_id_for_module = {
    for key, cfg in var.linux_vms : key => (
      !cfg.backup_enabled ? null : (
        local.linux_uses_shared_backup_rsv[key] ? local.shared_backup_policy_id : local.linux_per_stack_backup_policy_id[key]
      )
    )
  }

  any_boot_diagnostics_enabled = (
    length(var.linux_vms) > 0 && contains([for v in var.linux_vms : v.boot_diagnostics_enabled], true)
  )

  shared_boot_diagnostics_uri_candidates = flatten(azurerm_storage_account.shared_boot_diagnostics[*].primary_blob_endpoint)
  shared_boot_diagnostics_blob_endpoint = (
    length(local.shared_boot_diagnostics_uri_candidates) > 0 ? local.shared_boot_diagnostics_uri_candidates[0] : null
  )
}
