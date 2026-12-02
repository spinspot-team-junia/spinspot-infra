resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  tags                = local.tags
}

resource "azurerm_monitor_action_group" "email" {
  name                = "ag-${local.name}"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "laundry"
  tags                = local.tags

  email_receiver {
    name                    = "team"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }
}

# ---------------- Availability test: GET /health from 3 European locations ----------------
resource "azurerm_application_insights_standard_web_test" "health" {
  count                   = local.apps
  name                    = "webtest-${local.name}-health"
  location                = azurerm_resource_group.main.location
  resource_group_name     = azurerm_resource_group.main.name
  application_insights_id = azurerm_application_insights.main.id
  frequency               = 300
  timeout                 = 30
  enabled                 = true
  geo_locations           = ["emea-fr-pra-edge", "emea-nl-ams-azr", "emea-gb-db3-azr"]

  # Azure requires the hidden-link tag pointing to the App Insights resource.
  tags = merge(local.tags, {
    "hidden-link:${azurerm_application_insights.main.id}" = "Resource"
  })

  request {
    url = "https://${azurerm_container_app.web[0].ingress[0].fqdn}/health"
  }

  validation_rules {
    expected_status_code = 200
  }
}

# ---------------- Alert 1: availability ----------------
resource "azurerm_monitor_metric_alert" "availability" {
  count               = local.apps
  name                = "alert-${local.name}-availability"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [
    azurerm_application_insights_standard_web_test.health[0].id,
    azurerm_application_insights.main.id,
  ]
  description = "The /health endpoint fails from at least 2 of 3 test locations."
  severity    = 1
  frequency   = "PT1M"
  window_size = "PT5M"
  tags        = local.tags

  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.health[0].id
    component_id          = azurerm_application_insights.main.id
    failed_location_count = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}

# ---------------- Alert 2: HTTP 5xx ----------------
resource "azurerm_monitor_metric_alert" "http_5xx" {
  count               = local.apps
  name                = "alert-${local.name}-http5xx"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_container_app.web[0].id]
  description         = "More than 5 HTTP 5xx responses in 5 minutes."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.App/containerApps"
    metric_name      = "Requests"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 5

    dimension {
      name     = "statusCodeCategory"
      operator = "Include"
      values   = ["5xx"]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}

# ---------------- Alert 3: high latency ----------------
resource "azurerm_monitor_metric_alert" "latency" {
  name                = "alert-${local.name}-latency"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights.main.id]
  description         = "Average server response time above 1.5 s over 5 minutes."
  severity            = 3
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "microsoft.insights/components"
    metric_name      = "requests/duration"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 1500
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}

# ---------------- Alert 4: reporter job failures (log query) ----------------
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "report_failed" {
  # skip_query_validation: the log table only appears once the first container has logged.
  name                  = "alert-${local.name}-report-failed"
  resource_group_name   = azurerm_resource_group.main.name
  location              = azurerm_resource_group.main.location
  scopes                = [azurerm_log_analytics_workspace.main.id]
  description           = "The usage reporter job logged 'Report failed' in the last hour."
  severity              = 3
  evaluation_frequency  = "PT15M"
  window_duration       = "PT1H"
  skip_query_validation = true
  tags                  = local.tags

  criteria {
    query = <<-KQL
      ContainerAppConsoleLogs_CL
      | where Log_s has "Report failed"
    KQL
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 0
  }

  action {
    action_groups = [azurerm_monitor_action_group.email.id]
  }

  # creates the log table
  depends_on = [azurerm_container_app_environment.main]
}

# ---------------- Dashboard (Azure Monitor Workbook) ----------------
resource "random_uuid" "workbook" {}

resource "azurerm_application_insights_workbook" "dashboard" {
  name                = random_uuid.workbook.result
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  display_name        = "SpinSpot - operations dashboard"
  source_id           = lower(azurerm_log_analytics_workspace.main.id)
  tags                = local.tags

  data_json = jsonencode({
    version = "Notebook/1.0"
    items   = [
      {
        type    = 1
        name    = "title"
        content = { json = "# 🧺 SpinSpot — operations\nTraffic, errors, latency and reporter job runs (last 24 h)." }
      },
      {
        type    = 3
        name    = "requests"
        content = {
          version       = "KqlItem/1.0"
          title         = "Requests per 5 min by status code"
          query         = "AppRequests | where TimeGenerated > ago(24h) | summarize count() by bin(TimeGenerated, 5m), ResultCode | render timechart"
          size          = 0
          queryType     = 0
          resourceType  = "microsoft.operationalinsights/workspaces"
          visualization = "timechart"
        }
      },
      {
        type    = 3
        name    = "latency"
        content = {
          version       = "KqlItem/1.0"
          title         = "Response time (ms): average and p95"
          query         = "AppRequests | where TimeGenerated > ago(24h) | summarize avg(DurationMs), percentile(DurationMs, 95) by bin(TimeGenerated, 5m) | render timechart"
          size          = 0
          queryType     = 0
          resourceType  = "microsoft.operationalinsights/workspaces"
          visualization = "timechart"
        }
      },
      {
        type    = 3
        name    = "availability"
        content = {
          version       = "KqlItem/1.0"
          title         = "Availability (%) by test location"
          query         = "AppAvailabilityResults | where TimeGenerated > ago(24h) | summarize Availability = 100.0 * countif(Success == true) / count() by Location"
          size          = 0
          queryType     = 0
          resourceType  = "microsoft.operationalinsights/workspaces"
          visualization = "barchart"
        }
      },
      {
        type    = 3
        name    = "reporter"
        content = {
          version       = "KqlItem/1.0"
          title         = "Reporter job logs"
          query         = "ContainerAppConsoleLogs_CL | where ContainerJobName_s has 'report' | project TimeGenerated, Log_s | order by TimeGenerated desc | take 50"
          size          = 0
          queryType     = 0
          resourceType  = "microsoft.operationalinsights/workspaces"
          visualization = "table"
        }
      },
    ]
    fallbackResourceIds = [lower(azurerm_log_analytics_workspace.main.id)]
  })
}
