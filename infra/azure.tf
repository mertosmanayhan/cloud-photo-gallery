resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  kv_admins = {
    human = var.admin_object_id
    ci    = azuread_service_principal.ci.object_id
  }
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${var.prefix}"
  location = var.azure_location
}

# ---------------------------------------------------------------------------
# Front end: Static Web Apps (Free plan, scales to zero cost)
# ---------------------------------------------------------------------------
resource "azurerm_static_web_app" "web" {
  name                = "swa-${var.prefix}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.swa_location
  sku_tier            = "Free"
  sku_size            = "Free"
}

# ---------------------------------------------------------------------------
# Azure Table Storage: audit log of uploads. The AWS Lambda writes here
# directly (cross-cloud) using an Entra service principal.
# (App Service plans / Azure Functions are blocked on this subscription:
#  "not allowed to create or update the serverfarm".)
# ---------------------------------------------------------------------------
moved {
  from = azurerm_storage_account.func
  to   = azurerm_storage_account.events
}

resource "azurerm_storage_account" "events" {
  name                            = "st${var.prefix}${random_string.suffix.result}"
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
}

resource "azurerm_storage_table" "events" {
  name                 = "photoevents"
  storage_account_name = azurerm_storage_account.events.name
}

# Service principal the AWS Lambda uses to call Azure
resource "azuread_application" "ingest" {
  display_name = "cloud-photo-gallery-ingest"
  owners       = [var.admin_object_id]
}

resource "azuread_service_principal" "ingest" {
  client_id = azuread_application.ingest.client_id
  owners    = [var.admin_object_id]
}

resource "azuread_application_password" "ingest" {
  application_id    = azuread_application.ingest.id
  display_name      = "aws-lambda-processor"
  end_date_relative = "2160h" # 90 days
}

resource "azurerm_role_assignment" "ingest_table" {
  scope                = azurerm_storage_account.events.id
  role_definition_name = "Storage Table Data Contributor"
  principal_id         = azuread_service_principal.ingest.object_id
}

# ---------------------------------------------------------------------------
# Key Vault: system of record for the Azure credential used by the Lambda.
# The runtime copy lives in AWS Secrets Manager (see aws.tf).
# ---------------------------------------------------------------------------
resource "azurerm_key_vault" "main" {
  name                       = "kv-${var.prefix}-${random_string.suffix.result}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azuread_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
}

resource "azurerm_role_assignment" "kv_admin" {
  for_each             = local.kv_admins
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = each.value
}

resource "azurerm_key_vault_secret" "ingest" {
  name         = "ingest-client-secret"
  value        = azuread_application_password.ingest.value
  key_vault_id = azurerm_key_vault.main.id
  content_type = "Entra client secret, AWS Lambda -> Azure Table Storage"

  depends_on = [azurerm_role_assignment.kv_admin]
}
