# Storage account with two storage services:
#   - Table "machines": one entity per washer/dryer (end time, who started it)
#   - Table "cycles": append-only log of started cycles (both tables created by the app)
#   - Blob container "reports": hourly usage report JSON written by the reporter job
#
# LRS: machine state expires within an hour (a lost cycle = one resident re-taps
# "start") and reports are rebuilt every hour from the log, so zone/geo replication is
# not worth the extra cost.

resource "azurerm_storage_account" "main" {
  name                            = "st${local.flat}"
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_kind                    = "StorageV2"
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  access_tier                     = "Hot"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  tags                            = local.tags

  blob_properties {
    delete_retention_policy {
      days = 7
    }
  }

  # Public endpoint closed except for the Terraform operators' IPs.
  # The app reaches the account through the private endpoints in snet-data.
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices", "Logging", "Metrics"]
    ip_rules       = var.admin_ip_addresses
  }
}

resource "azurerm_storage_container" "reports" {
  name                  = "reports"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

# Lifecycle: dated report copies go to Cool after 30 days and are deleted after 90.
resource "azurerm_storage_management_policy" "main" {
  storage_account_id = azurerm_storage_account.main.id

  rule {
    name    = "report-history"
    enabled = true
    filters {
      prefix_match = ["reports/history/"]
      blob_types   = ["blockBlob"]
    }
    actions {
      base_blob {
        tier_to_cool_after_days_since_modification_greater_than = 30
        delete_after_days_since_modification_greater_than       = 90
      }
    }
  }
}

# Private endpoints (blob + table) in the data subnet
resource "azurerm_private_endpoint" "storage" {
  for_each            = toset(["blob", "table"])
  name                = "pe-${local.name}-st-${each.key}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  subnet_id           = azurerm_subnet.data.id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-st-${each.key}"
    private_connection_resource_id = azurerm_storage_account.main.id
    subresource_names              = [each.key]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones[each.key].id]
  }
}
