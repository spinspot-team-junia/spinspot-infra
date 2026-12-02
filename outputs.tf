output "resource_group_name" {
  value = azurerm_resource_group.main.name
}

output "app_url" {
  description = "Public URL of the web app (empty until deploy_apps = true)."
  value       = var.deploy_apps ? "https://${azurerm_container_app.web[0].ingress[0].fqdn}" : ""
}

output "acr_name" {
  value = azurerm_container_registry.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "image" {
  description = "Image the apps run."
  value       = local.image
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "container_app_name" {
  value = var.deploy_apps ? azurerm_container_app.web[0].name : ""
}

output "container_job_name" {
  value = var.deploy_apps ? azurerm_container_app_job.reporter[0].name : ""
}

output "managed_identity_client_id" {
  value = azurerm_user_assigned_identity.app.client_id
}

output "application_insights_name" {
  value = azurerm_application_insights.main.name
}

output "residence_code" {
  description = "Code residents type on the login page (print it on the laundry room doors)."
  value       = random_password.residence_code.result
  sensitive   = true
}
