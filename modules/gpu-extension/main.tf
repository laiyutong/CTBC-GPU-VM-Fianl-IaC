locals {
  extension_name = lower(var.operating_system) == "linux" ? "NvidiaGpuDriverLinux" : "NvidiaGpuDriverWindows"
  publisher      = "Microsoft.HpcCompute"
  extension_type = lower(var.operating_system) == "linux" ? "NvidiaGpuDriverLinux" : "NvidiaGpuDriverWindows"
}

resource "azurerm_virtual_machine_extension" "cloud_init_wait" {
  count = var.enabled && var.wait_for_cloud_init && lower(var.operating_system) == "linux" ? length(var.virtual_machine_ids) : 0

  name                       = "WaitForCloudInit"
  virtual_machine_id         = var.virtual_machine_ids[count.index]
  publisher                  = "Microsoft.Azure.Extensions"
  type                       = "CustomScript"
  type_handler_version       = "2.1"
  auto_upgrade_minor_version = true

  settings = jsonencode({
    commandToExecute = "cloud-init status --wait 2>/dev/null || while [ ! -f /var/lib/cloud/instance/boot-finished ]; do sleep 5; done"
  })

  lifecycle {
    ignore_changes = [tags]
  }
}

resource "azurerm_virtual_machine_extension" "gpu_driver" {
  count = var.enabled ? length(var.virtual_machine_ids) : 0

  name                       = local.extension_name
  virtual_machine_id         = var.virtual_machine_ids[count.index]
  publisher                  = local.publisher
  type                       = local.extension_type
  type_handler_version       = "1.9"
  auto_upgrade_minor_version = true

  lifecycle {
    ignore_changes = [tags]
  }

  depends_on = [azurerm_virtual_machine_extension.cloud_init_wait]
}
