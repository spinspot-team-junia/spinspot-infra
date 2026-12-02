# Two compute components with different purposes, same Docker image:
#   1. Container App      -> the web app (always-on, HTTP autoscaling, public ingress)
#   2. Container Apps Job -> the usage reporter (cron, runs ~10 s every hour, then stops)

resource "azurerm_container_registry" "main" {
  # Admin user disabled: image pulls use the managed identity.
  name                = "acr${local.flat}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

resource "azurerm_container_app_environment" "main" {
  # External (not internal) load balancer = public entry point (Azure LB + Envoy ingress).
  name                               = "cae-${local.name}"
  location                           = azurerm_resource_group.main.location
  resource_group_name                = azurerm_resource_group.main.name
  log_analytics_workspace_id         = azurerm_log_analytics_workspace.main.id
  infrastructure_subnet_id           = azurerm_subnet.app.id
  infrastructure_resource_group_name = "ME_${azurerm_resource_group.main.name}"
  internal_load_balancer_enabled     = false
  tags                               = local.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  depends_on = [azurerm_subnet_network_security_group_association.app]
}

# ---------------- 1. Web app ----------------
resource "azurerm_container_app" "web" {
  count                        = local.apps
  name                         = "ca-${local.name}-web"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  # Key Vault references: Container Apps fetches the values with the managed identity.
  secret {
    name                = "flask-secret-key"
    key_vault_secret_id = azurerm_key_vault_secret.flask_secret.versionless_id
    identity            = azurerm_user_assigned_identity.app.id
  }
  secret {
    name                = "appinsights-connection-string"
    key_vault_secret_id = azurerm_key_vault_secret.appinsights.versionless_id
    identity            = azurerm_user_assigned_identity.app.id
  }
  secret {
    name                = "residence-code"
    key_vault_secret_id = azurerm_key_vault_secret.residence_code.versionless_id
    identity            = azurerm_user_assigned_identity.app.id
  }

  ingress {
    external_enabled = true
    target_port      = 8000
    transport        = "auto"
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = var.min_replicas
    max_replicas = var.max_replicas

    http_scale_rule {
      name                = "http-50"
      concurrent_requests = "50"
    }

    container {
      name   = "web"
      image  = local.image
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.app.client_id
      }
      env {
        name  = "STORAGE_ACCOUNT_NAME"
        value = azurerm_storage_account.main.name
      }
      env {
        name  = "REPORTS_CONTAINER"
        value = azurerm_storage_container.reports.name
      }
      env {
        name  = "CYCLES_TABLE"
        value = "cycles"
      }
      env {
        name  = "MACHINES_TABLE"
        value = "machines"
      }
      env {
        name        = "FLASK_SECRET_KEY"
        secret_name = "flask-secret-key"
      }
      env {
        name        = "RESIDENCE_CODE"
        secret_name = "residence-code"
      }
      env {
        name        = "APPLICATIONINSIGHTS_CONNECTION_STRING"
        secret_name = "appinsights-connection-string"
      }

      liveness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/health"
      }
      readiness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/health"
      }
    }
  }

  depends_on = [time_sleep.rbac_propagation, azurerm_private_endpoint.keyvault]
}

# ---------------- 2. Scheduled usage reporter job ----------------
resource "azurerm_container_app_job" "reporter" {
  count                        = local.apps
  name                         = "caj-${local.name}-report"
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 120
  replica_retry_limit          = 1
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  secret {
    name                = "appinsights-connection-string"
    key_vault_secret_id = azurerm_key_vault_secret.appinsights.versionless_id
    identity            = azurerm_user_assigned_identity.app.id
  }

  schedule_trigger_config {
    cron_expression          = var.report_cron
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name    = "reporter"
      image   = local.image
      cpu     = 0.25
      memory  = "0.5Gi"
      command = ["python", "reporter.py"]

      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.app.client_id
      }
      env {
        name  = "STORAGE_ACCOUNT_NAME"
        value = azurerm_storage_account.main.name
      }
      env {
        name  = "REPORTS_CONTAINER"
        value = azurerm_storage_container.reports.name
      }
      env {
        name  = "CYCLES_TABLE"
        value = "cycles"
      }
      env {
        name        = "APPLICATIONINSIGHTS_CONNECTION_STRING"
        secret_name = "appinsights-connection-string"
      }
    }
  }

  depends_on = [time_sleep.rbac_propagation, azurerm_private_endpoint.keyvault]
}
