# Demo pipeline (D-015): publisher Lambda -> Solace REST (private, port 9000) ... SQS -> consumer
# Lambda -> DynamoDB. Lambda zips are built first:
#   dotnet publish src/Publisher -c Release -r linux-x64 --self-contained false -o artifacts/publisher
#   dotnet publish src/Consumer  -c Release -r linux-x64 --self-contained false -o artifacts/consumer

locals {
  artifacts = "${path.module}/../artifacts"
}

# --- DynamoDB: processed events (observer page data source) -------------------------------
resource "aws_dynamodb_table" "events" {
  name         = "${var.prefix}-events"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "eventId"

  attribute {
    name = "eventId"
    type = "S"
  }

  ttl {
    attribute_name = "expiresAt"
    enabled        = true
  }

  server_side_encryption {
    enabled = true
  }
}

# --- Network: only the publisher Lambda may reach broker REST messaging (9000) ----------------
resource "aws_security_group" "publisher_lambda" {
  name        = "${var.prefix}-publisher-lambda"
  description = "Publisher Lambda ENIs. Egress only to the broker REST port."
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.prefix}-publisher-lambda" }
}

resource "aws_vpc_security_group_egress_rule" "publisher_to_broker" {
  security_group_id            = aws_security_group.publisher_lambda.id
  description                  = "Solace REST messaging"
  ip_protocol                  = "tcp"
  from_port                    = 9000
  to_port                      = 9000
  referenced_security_group_id = aws_security_group.broker.id
}

resource "aws_vpc_security_group_ingress_rule" "broker_from_publisher" {
  security_group_id            = aws_security_group.broker.id
  description                  = "Solace REST messaging from publisher Lambda only"
  ip_protocol                  = "tcp"
  from_port                    = 9000
  to_port                      = 9000
  referenced_security_group_id = aws_security_group.publisher_lambda.id
}

# --- Shared Lambda trust -----------------------------------------------------------------
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# --- Publisher Lambda ----------------------------------------------------------------------
data "archive_file" "publisher" {
  type        = "zip"
  source_dir  = "${local.artifacts}/publisher"
  output_path = "${local.artifacts}/publisher.zip"
}

resource "aws_iam_role" "publisher" {
  name               = "${var.prefix}-publisher"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# ENI management in the VPC + CloudWatch Logs. No other AWS access needed (credentials via env, D-005).
resource "aws_iam_role_policy_attachment" "publisher_vpc" {
  role       = aws_iam_role.publisher.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_cloudwatch_log_group" "publisher" {
  name              = "/aws/lambda/${var.prefix}-publisher"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "publisher" {
  function_name    = "${var.prefix}-publisher"
  role             = aws_iam_role.publisher.arn
  runtime          = "dotnet10"
  architectures    = ["x86_64"]
  handler          = "Publisher::SolacePlayground.Publisher.Function::Handler"
  filename         = data.archive_file.publisher.output_path
  source_code_hash = data.archive_file.publisher.output_base64sha256
  memory_size      = 512
  timeout          = 10

  vpc_config {
    subnet_ids         = aws_subnet.private[*].id
    security_group_ids = [aws_security_group.publisher_lambda.id]
  }

  environment {
    variables = {
      BROKER_REST_URL = "http://${aws_instance.broker.private_ip}:9000"
      BROKER_USERNAME = "pg-publisher"
      BROKER_PASSWORD = random_password.broker_client["publisher"].result # D-005: KMS-encrypted env var
      TOPIC           = "demo/message/submitted/v1"
    }
  }

  depends_on = [aws_cloudwatch_log_group.publisher, aws_iam_role_policy_attachment.publisher_vpc]
}

# --- Consumer Lambda ------------------------------------------------------------------------
data "archive_file" "consumer" {
  type        = "zip"
  source_dir  = "${local.artifacts}/consumer"
  output_path = "${local.artifacts}/consumer.zip"
}

resource "aws_iam_role" "consumer" {
  name               = "${var.prefix}-consumer"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "consumer_logs" {
  role       = aws_iam_role.consumer.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "consumer" {
  statement {
    sid       = "ConsumeEventsQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:ChangeMessageVisibility"]
    resources = [aws_sqs_queue.events.arn]
  }
  statement {
    sid       = "WriteProcessedEvents"
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem"]
    resources = [aws_dynamodb_table.events.arn]
  }
}

resource "aws_iam_role_policy" "consumer" {
  name   = "consume-and-persist"
  role   = aws_iam_role.consumer.id
  policy = data.aws_iam_policy_document.consumer.json
}

resource "aws_cloudwatch_log_group" "consumer" {
  name              = "/aws/lambda/${var.prefix}-consumer"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "consumer" {
  function_name    = "${var.prefix}-consumer"
  role             = aws_iam_role.consumer.arn
  runtime          = "dotnet10"
  architectures    = ["x86_64"]
  handler          = "Consumer::SolacePlayground.Consumer.Function::Handler"
  filename         = data.archive_file.consumer.output_path
  source_code_hash = data.archive_file.consumer.output_base64sha256
  memory_size      = 512
  timeout          = 30 # SQS visibility timeout is 180 s (>= 6x)

  environment {
    variables = {
      TABLE_NAME     = aws_dynamodb_table.events.name
      RETENTION_DAYS = "30"
    }
  }

  depends_on = [aws_cloudwatch_log_group.consumer, aws_iam_role_policy.consumer]
}

resource "aws_lambda_event_source_mapping" "consumer" {
  event_source_arn                   = aws_sqs_queue.events.arn
  function_name                      = aws_lambda_function.consumer.arn
  batch_size                         = 5
  maximum_batching_window_in_seconds = 0
  function_response_types            = ["ReportBatchItemFailures"]
  scaling_config {
    maximum_concurrency = 2
  }
}
