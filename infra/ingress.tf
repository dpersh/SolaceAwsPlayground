# M2: Ingress REST API. Solace RDP -> POST /v1/events -> SQS SendMessage (AWS service integration).
# Acknowledgement boundary: 200 ONLY when SQS returned a MessageId; anything else -> 502 so the
# broker keeps the message and retries (D-006). Auth: API key header + broker-EIP allowlist (D-004).

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  # Fault injection (sandbox only, default off): point the integration at a queue that does not exist.
  ingress_queue_name = var.ingress_force_failure ? "${aws_sqs_queue.events.name}-forced-failure" : aws_sqs_queue.events.name
  # Query protocol: the raw body MUST be URL-encoded, or '&' and '+' corrupt/truncate the message.
  sqs_request_template = "Action=SendMessage&MessageBody=$util.urlEncode($input.body)"
}

resource "aws_api_gateway_rest_api" "ingress" {
  name        = "${var.prefix}-ingress"
  description = "Solace RDP ingress -> SQS. Broker EIP + API key only."
  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

# Allow only the broker's Elastic IP; everything else is denied before auth/integration.
data "aws_iam_policy_document" "ingress_resource_policy" {
  statement {
    effect    = "Allow"
    actions   = ["execute-api:Invoke"]
    resources = ["${aws_api_gateway_rest_api.ingress.execution_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
  statement {
    effect    = "Deny"
    actions   = ["execute-api:Invoke"]
    resources = ["${aws_api_gateway_rest_api.ingress.execution_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "NotIpAddress"
      variable = "aws:SourceIp"
      values   = concat(["${aws_eip.broker.public_ip}/32"], var.ingress_extra_allowed_cidrs)
    }
  }
}

resource "aws_api_gateway_rest_api_policy" "ingress" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  policy      = data.aws_iam_policy_document.ingress_resource_policy.json
}

resource "aws_api_gateway_resource" "v1" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  parent_id   = aws_api_gateway_rest_api.ingress.root_resource_id
  path_part   = "v1"
}

resource "aws_api_gateway_resource" "events" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  parent_id   = aws_api_gateway_resource.v1.id
  path_part   = "events"
}

resource "aws_api_gateway_method" "post_events" {
  rest_api_id      = aws_api_gateway_rest_api.ingress.id
  resource_id      = aws_api_gateway_resource.events.id
  http_method      = "POST"
  authorization    = "NONE"
  api_key_required = true
}

# --- IAM role API Gateway assumes to call sqs:SendMessage on the one queue -------------
# NOTE (observed M2): an aws:SourceAccount condition here broke the integration -
# "API Gateway does not have permission to assume the provided role" (HTTP 500 on every call).
# API Gateway does not supply that key when assuming integration/CloudWatch roles. Attaching the
# role to an API requires iam:PassRole on it, which other accounts cannot obtain (D-013).
data "aws_iam_policy_document" "apigw_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["apigateway.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ingress_sqs" {
  name               = "${var.prefix}-ingress-sqs"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume.json
}

data "aws_iam_policy_document" "ingress_sqs" {
  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.events.arn]
  }
}

resource "aws_iam_role_policy" "ingress_sqs" {
  name   = "send-to-events-queue"
  role   = aws_iam_role.ingress_sqs.id
  policy = data.aws_iam_policy_document.ingress_sqs.json
}

# --- Integration -------------------------------------------------------------------------
resource "aws_api_gateway_integration" "sqs" {
  rest_api_id             = aws_api_gateway_rest_api.ingress.id
  resource_id             = aws_api_gateway_resource.events.id
  http_method             = aws_api_gateway_method.post_events.http_method
  type                    = "AWS"
  integration_http_method = "POST"
  uri                     = "arn:aws:apigateway:${var.region}:sqs:path/${local.account_id}/${local.ingress_queue_name}"
  credentials             = aws_iam_role.ingress_sqs.arn
  passthrough_behavior    = "NEVER" # unknown Content-Type -> 415, never forwarded raw
  timeout_milliseconds    = 10000

  request_parameters = {
    "integration.request.header.Content-Type" = "'application/x-www-form-urlencoded'"
  }
  # The Content-Type the RDP sends is not yet verified (integration-notes); accept JSON and text.
  request_templates = {
    "application/json" = local.sqs_request_template
    "text/plain"       = local.sqs_request_template
  }
}

resource "aws_api_gateway_method_response" "ok" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  resource_id = aws_api_gateway_resource.events.id
  http_method = aws_api_gateway_method.post_events.http_method
  status_code = "200"
}

resource "aws_api_gateway_method_response" "bad_gateway" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  resource_id = aws_api_gateway_resource.events.id
  http_method = aws_api_gateway_method.post_events.http_method
  status_code = "502"
}

# SQS 2xx -> 200, but only if a MessageId is present (belt and braces).
resource "aws_api_gateway_integration_response" "ok" {
  rest_api_id       = aws_api_gateway_rest_api.ingress.id
  resource_id       = aws_api_gateway_resource.events.id
  http_method       = aws_api_gateway_method.post_events.http_method
  status_code       = aws_api_gateway_method_response.ok.status_code
  selection_pattern = "2\\d{2}"
  response_templates = {
    "application/json" = <<-VTL
      #set($id = $input.path('$.SendMessageResponse.SendMessageResult.MessageId'))
      #if("$!id" == "")
      #set($context.responseOverride.status = 502)
      {"accepted":false,"error":"sqs_response_without_message_id"}
      #else
      {"accepted":true,"sqsMessageId":"$id","requestId":"$context.requestId"}
      #end
    VTL
  }
  depends_on = [aws_api_gateway_integration.sqs]
}

# Default (no selection pattern): every non-2xx SQS/integration outcome -> 502. No blanket 200.
resource "aws_api_gateway_integration_response" "bad_gateway" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  resource_id = aws_api_gateway_resource.events.id
  http_method = aws_api_gateway_method.post_events.http_method
  status_code = aws_api_gateway_method_response.bad_gateway.status_code
  response_templates = {
    "application/json" = "{\"accepted\":false,\"error\":\"sqs_rejected\",\"requestId\":\"$context.requestId\"}"
  }
  depends_on = [aws_api_gateway_integration.sqs]
}

# --- Deployment, stage, logging, throttling, API key -------------------------------------
resource "aws_api_gateway_deployment" "ingress" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  triggers = {
    redeploy = sha1(jsonencode([
      aws_api_gateway_resource.events.id,
      aws_api_gateway_method.post_events.id,
      aws_api_gateway_integration.sqs,
      aws_api_gateway_integration_response.ok,
      aws_api_gateway_integration_response.bad_gateway,
      aws_api_gateway_rest_api_policy.ingress.policy,
    ]))
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudwatch_log_group" "ingress_access" {
  name              = "/${var.prefix}/ingress-access"
  retention_in_days = var.log_retention_days
}

# API Gateway needs an account-level CloudWatch role to write logs (one per Region; D-011).
resource "aws_iam_role" "apigw_cloudwatch" {
  name               = "${var.prefix}-apigw-cloudwatch"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume.json # same trust; see note above
}

resource "aws_iam_role_policy_attachment" "apigw_cloudwatch" {
  role       = aws_iam_role.apigw_cloudwatch.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "this" {
  cloudwatch_role_arn = aws_iam_role.apigw_cloudwatch.arn
  depends_on          = [aws_iam_role_policy_attachment.apigw_cloudwatch]
}

resource "aws_api_gateway_stage" "v1" {
  rest_api_id   = aws_api_gateway_rest_api.ingress.id
  deployment_id = aws_api_gateway_deployment.ingress.id
  stage_name    = "v1"

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.ingress_access.arn
    format = jsonencode({
      requestId          = "$context.requestId"
      time               = "$context.requestTime"
      sourceIp           = "$context.identity.sourceIp"
      status             = "$context.status"
      integrationStatus  = "$context.integration.status"
      integrationLatency = "$context.integration.latency"
      responseLatency    = "$context.responseLatency"
      userAgent          = "$context.identity.userAgent"
      error              = "$context.error.message"
      wafOrPolicy        = "$context.error.responseType"
    })
  }
  depends_on = [aws_api_gateway_account.this]
}

resource "aws_api_gateway_method_settings" "v1" {
  rest_api_id = aws_api_gateway_rest_api.ingress.id
  stage_name  = aws_api_gateway_stage.v1.stage_name
  method_path = "*/*"
  settings {
    throttling_rate_limit  = 20
    throttling_burst_limit = 40
    metrics_enabled        = true
    logging_level          = "ERROR"
    data_trace_enabled     = false # never log payloads
  }
}

# High-entropy API key; value also stored in Secrets Manager for the broker's RDP config.
resource "random_password" "ingress_api_key" {
  length  = 40
  special = false
}

resource "aws_api_gateway_api_key" "broker" {
  name  = "${var.prefix}-broker-rdp"
  value = random_password.ingress_api_key.result
}

resource "aws_api_gateway_usage_plan" "broker" {
  name = "${var.prefix}-broker-rdp"
  api_stages {
    api_id = aws_api_gateway_rest_api.ingress.id
    stage  = aws_api_gateway_stage.v1.stage_name
  }
  throttle_settings {
    rate_limit  = 20
    burst_limit = 40
  }
}

resource "aws_api_gateway_usage_plan_key" "broker" {
  key_id        = aws_api_gateway_api_key.broker.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.broker.id
}

resource "aws_secretsmanager_secret" "ingress_api_key" {
  name                    = "${var.prefix}/ingress/api-key"
  description             = "API key the Solace RDP sends in x-api-key to the ingress REST API."
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "ingress_api_key" {
  secret_id     = aws_secretsmanager_secret.ingress_api_key.id
  secret_string = random_password.ingress_api_key.result
}
