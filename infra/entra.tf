data "azuread_client_config" "current" {}
data "azurerm_subscription" "current" {}

# ---------------------------------------------------------------------------
# Entra ID app registration: the SPA signs users in and requests a token for
# its own API scope. API Gateway (AWS) validates that token.
# ---------------------------------------------------------------------------
resource "random_uuid" "scope_id" {}

resource "azuread_application" "app" {
  display_name     = "cloud-photo-gallery"
  sign_in_audience = "AzureADMyOrg"
  owners           = [var.admin_object_id]

  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = random_uuid.scope_id.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Access the photo gallery API"
      admin_consent_description  = "Allows the app to call the photo gallery API on behalf of the signed-in user."
      user_consent_display_name  = "Access the photo gallery API"
      user_consent_description   = "Allows the app to call the photo gallery API on your behalf."
    }
  }

  single_page_application {
    redirect_uris = [
      "https://${azurerm_static_web_app.web.default_host_name}/",
      "http://localhost:3000/",
    ]
  }

  # The identifier URI is managed by azuread_application_identifier_uri below
  # (it needs the client ID, which only exists after the application is created).
  lifecycle {
    ignore_changes = [identifier_uris]
  }
}

resource "azuread_application_identifier_uri" "app" {
  application_id = azuread_application.app.id
  identifier_uri = "api://${azuread_application.app.client_id}"
}

resource "azuread_service_principal" "app" {
  client_id = azuread_application.app.client_id
  owners    = [var.admin_object_id]
}

# Admin-consent the SPA to its own API so users never see a consent prompt.
resource "azuread_service_principal_delegated_permission_grant" "app" {
  service_principal_object_id          = azuread_service_principal.app.object_id
  resource_service_principal_object_id = azuread_service_principal.app.object_id
  claim_values                         = ["access_as_user"]
}
