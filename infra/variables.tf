variable "aws_region" {
  description = "AWS region. eu-north-1 is the only region the account's SCP allows."
  type        = string
  default     = "eu-north-1"
}

variable "azure_location" {
  description = "Azure region for most resources (westeurope is closed to new customers)."
  type        = string
  default     = "northeurope"
}

variable "swa_location" {
  description = "Static Web Apps only exists in a few regions."
  type        = string
  default     = "eastus2"
}

variable "subscription_id" {
  description = "Azure subscription ID (an identifier, not a secret)."
  type        = string
  default     = "69d2b3eb-2273-41ad-a795-78b00ec6e219"
}

variable "admin_object_id" {
  description = "Entra object ID of the human admin (gets Key Vault Secrets Officer). Not a secret."
  type        = string
  default     = "07b037e4-6dac-4c5b-992e-ad6435a3aec3"
}

variable "github_repo" {
  description = "GitHub repository (owner/name) allowed to assume the CI identities via OIDC."
  type        = string
  default     = "mertosmanayhan/cloud-photo-gallery"
}

variable "github_repo_oidc_id" {
  description = "Repo identifier as it appears in the GitHub OIDC subject claim (owner@id/repo@id). Not a secret."
  type        = string
  default     = "mertosmanayhan@183303886/cloud-photo-gallery@1493996443"
}

variable "prefix" {
  description = "Name prefix for all resources."
  type        = string
  default     = "photogal"
}
