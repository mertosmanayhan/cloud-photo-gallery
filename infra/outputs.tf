output "web_url" {
  value = local.web_origin
}

output "api_url" {
  value = aws_apigatewayv2_api.api.api_endpoint
}

output "tenant_id" {
  value = data.azuread_client_config.current.tenant_id
}

output "spa_client_id" {
  value = azuread_application.app.client_id
}

output "swa_name" {
  value = azurerm_static_web_app.web.name
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "events_storage_account" {
  value = azurerm_storage_account.events.name
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "bucket_name" {
  value = aws_s3_bucket.photos.bucket
}

output "ci_azure_client_id" {
  description = "Set as GitHub repo variable AZURE_CLIENT_ID."
  value       = azuread_application.ci.client_id
}

output "ci_aws_role_arn" {
  description = "Set as GitHub repo variable AWS_ROLE_ARN."
  value       = aws_iam_role.github.arn
}
