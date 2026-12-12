# ---------------------------------------------------------------------------
# GitHub Actions -> cloud access with OIDC (no long-lived keys anywhere).
# These resources are created by the first (bootstrap) apply, run by an admin.
# ---------------------------------------------------------------------------
locals {
  # GitHub emits the subject with immutable owner/repo IDs for this repository;
  # the classic name-based format is kept as well so either form works.
  gh_subjects = [
    "repo:${var.github_repo_oidc_id}:ref:refs/heads/main",
    "repo:${var.github_repo_oidc_id}:pull_request",
    "repo:${var.github_repo}:ref:refs/heads/main",
    "repo:${var.github_repo}:pull_request",
  ]
}

# --- Azure side: an app registration with federated credentials ---
resource "azuread_application" "ci" {
  display_name = "cloud-photo-gallery-ci"
  owners       = [var.admin_object_id]
}

resource "azuread_service_principal" "ci" {
  client_id = azuread_application.ci.client_id
  owners    = [var.admin_object_id]
}

resource "azuread_application_federated_identity_credential" "ci" {
  for_each       = toset(local.gh_subjects)
  application_id = azuread_application.ci.id
  display_name   = "github-${substr(md5(each.value), 0, 8)}-${endswith(each.value, "pull_request") ? "pull-request" : "main"}"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = each.value
}

resource "azurerm_role_assignment" "ci_contributor" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.ci.object_id
}

resource "azurerm_role_assignment" "ci_rbac" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = "User Access Administrator"
  principal_id         = azuread_service_principal.ci.object_id
}

# Lets the pipeline manage the app registrations in this tenant.
resource "azuread_directory_role" "app_admin" {
  display_name = "Application Administrator"
}

resource "azuread_directory_role_assignment" "ci" {
  role_id             = azuread_directory_role.app_admin.template_id
  principal_object_id = azuread_service_principal.ci.object_id
}

# --- AWS side: OIDC identity provider + role ---
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.gh_subjects
    }
  }
}

resource "aws_iam_role" "github" {
  name               = "${var.prefix}-github-actions"
  assume_role_policy = data.aws_iam_policy_document.github_assume.json
}

resource "aws_iam_role_policy_attachment" "github_admin" {
  role       = aws_iam_role.github.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
