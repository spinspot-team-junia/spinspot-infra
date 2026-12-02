resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  # name: e.g. spinspot-prod. flat: for names without dashes (storage, ACR, KV).
  name  = "${var.project}-${var.environment}"
  flat  = "${var.project}${random_string.suffix.result}"
  image = "${azurerm_container_registry.main.login_server}/spinspot:${var.app_image_tag}"
  apps  = var.deploy_apps ? 1 : 0

  # Mandatory tags, applied to every resource.
  tags = {
    owner       = var.owner
    project     = var.project
    environment = var.environment
    managed_by  = "terraform"
  }
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}
