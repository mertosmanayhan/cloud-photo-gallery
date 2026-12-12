data "aws_caller_identity" "current" {}

locals {
  account_id      = data.aws_caller_identity.current.account_id
  web_origin      = "https://${azurerm_static_web_app.web.default_host_name}"
  allowed_origins = [local.web_origin, "http://localhost:3000"]
  entra_issuer    = "https://login.microsoftonline.com/${data.azuread_client_config.current.tenant_id}/v2.0"
}

# ---------------------------------------------------------------------------
# Object storage: private bucket, accessed only through presigned URLs
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "photos" {
  bucket        = "${var.prefix}-uploads-${local.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "photos" {
  bucket                  = aws_s3_bucket.photos.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "photos" {
  bucket = aws_s3_bucket.photos.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_cors_configuration" "photos" {
  bucket = aws_s3_bucket.photos.id
  cors_rule {
    allowed_methods = ["PUT", "GET"]
    allowed_origins = local.allowed_origins
    allowed_headers = ["*"]
    max_age_seconds = 3000
  }
}

# Event: every upload triggers the processor Lambda
resource "aws_s3_bucket_notification" "photos" {
  bucket = aws_s3_bucket.photos.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.processor.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "uploads/"
  }

  depends_on = [aws_lambda_permission.s3_invoke_processor]
}

# ---------------------------------------------------------------------------
# Database
# ---------------------------------------------------------------------------
resource "aws_dynamodb_table" "photos" {
  name         = "${var.prefix}-photos"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "userId"
  range_key    = "photoId"

  attribute {
    name = "userId"
    type = "S"
  }
  attribute {
    name = "photoId"
    type = "S"
  }
}

# ---------------------------------------------------------------------------
# Secrets Manager: same shared secret as the Azure Key Vault
# ---------------------------------------------------------------------------
resource "aws_secretsmanager_secret" "azure_ingest" {
  name                    = "${var.prefix}/azure-ingest-client-secret"
  description             = "Entra client secret the processor Lambda uses to write to Azure Table Storage"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "azure_ingest" {
  secret_id     = aws_secretsmanager_secret.azure_ingest.id
  secret_string = azuread_application_password.ingest.value
}

# ---------------------------------------------------------------------------
# Lambda functions
# ---------------------------------------------------------------------------
data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${path.module}/../app/lambda/api"
  output_path = "${path.module}/.build/api.zip"
}

data "archive_file" "processor" {
  type        = "zip"
  source_dir  = "${path.module}/../app/lambda/processor"
  output_path = "${path.module}/.build/processor.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# --- API Lambda ---
resource "aws_iam_role" "api" {
  name               = "${var.prefix}-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "api_logs" {
  role       = aws_iam_role.api.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "api" {
  role = aws_iam_role.api.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:Query", "dynamodb:GetItem", "dynamodb:DeleteItem"]
        Resource = aws_dynamodb_table.photos.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.photos.arn}/uploads/*"
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${var.prefix}-api"
  retention_in_days = 7
}

resource "aws_lambda_function" "api" {
  function_name    = "${var.prefix}-api"
  role             = aws_iam_role.api.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  timeout          = 10
  memory_size      = 256

  environment {
    variables = {
      TABLE_NAME  = aws_dynamodb_table.photos.name
      BUCKET_NAME = aws_s3_bucket.photos.bucket
    }
  }

  depends_on = [aws_cloudwatch_log_group.api, aws_iam_role_policy_attachment.api_logs]
}

# --- Processor Lambda (event-driven: S3 ObjectCreated) ---
resource "aws_iam_role" "processor" {
  name               = "${var.prefix}-processor"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "processor_logs" {
  role       = aws_iam_role.processor.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "processor" {
  role = aws_iam_role.processor.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.photos.arn}/uploads/*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem"]
        Resource = aws_dynamodb_table.photos.arn
      },
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_secretsmanager_secret.azure_ingest.arn
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "processor" {
  name              = "/aws/lambda/${var.prefix}-processor"
  retention_in_days = 7
}

resource "aws_lambda_function" "processor" {
  function_name    = "${var.prefix}-processor"
  role             = aws_iam_role.processor.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      TABLE_NAME      = aws_dynamodb_table.photos.name
      SECRET_ID       = aws_secretsmanager_secret.azure_ingest.arn
      AZURE_TENANT_ID = data.azuread_client_config.current.tenant_id
      AZURE_CLIENT_ID = azuread_application.ingest.client_id
      TABLE_ENDPOINT  = azurerm_storage_account.events.primary_table_endpoint
    }
  }

  depends_on = [aws_cloudwatch_log_group.processor, aws_iam_role_policy_attachment.processor_logs]
}

resource "aws_lambda_permission" "s3_invoke_processor" {
  statement_id   = "AllowS3Invoke"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.processor.function_name
  principal      = "s3.amazonaws.com"
  source_arn     = aws_s3_bucket.photos.arn
  source_account = local.account_id
}

# ---------------------------------------------------------------------------
# API: API Gateway HTTP API. The JWT authorizer validates the Entra ID token.
# ---------------------------------------------------------------------------
resource "aws_apigatewayv2_api" "api" {
  name          = "${var.prefix}-api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = local.allowed_origins
    allow_methods = ["GET", "POST", "DELETE", "OPTIONS"]
    allow_headers = ["authorization", "content-type"]
    max_age       = 3600
  }
}

resource "aws_apigatewayv2_authorizer" "entra" {
  api_id           = aws_apigatewayv2_api.api.id
  name             = "entra-id"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    audience = [azuread_application.app.client_id]
    issuer   = local.entra_issuer
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "routes" {
  for_each           = toset(["GET /photos", "POST /photos/upload-url", "DELETE /photos/{photoId}"])
  api_id             = aws_apigatewayv2_api.api.id
  route_key          = each.value
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.entra.id
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.api.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = 20
    throttling_rate_limit  = 10
  }
}

resource "aws_lambda_permission" "apigw_invoke_api" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.api.execution_arn}/*/*"
}


moved {
  from = aws_secretsmanager_secret.webhook
  to   = aws_secretsmanager_secret.azure_ingest
}

moved {
  from = aws_secretsmanager_secret_version.webhook
  to   = aws_secretsmanager_secret_version.azure_ingest
}
