# M2: SQS buffer between the Solace RDP handoff and the consumer Lambda (M3).

resource "aws_sqs_queue" "events_dlq" {
  name                      = "${var.prefix}-events-dlq"
  message_retention_seconds = 1209600 # 14 days
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "events" {
  name                       = "${var.prefix}-events"
  message_retention_seconds  = 345600 # 4 days
  visibility_timeout_seconds = 180    # >= 6 x consumer timeout (30 s) + batching window (0)
  receive_wait_time_seconds  = 20     # long polling
  sqs_managed_sse_enabled    = true   # sandbox: SSE-SQS; production would use a customer-managed KMS key

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.events_dlq.arn
    maxReceiveCount     = 5
  })
}

# Only the main queue may redrive into the DLQ.
resource "aws_sqs_queue_redrive_allow_policy" "events_dlq" {
  queue_url = aws_sqs_queue.events_dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.events.arn]
  })
}

# Deny any non-TLS access to either queue.
data "aws_iam_policy_document" "sqs_tls_only" {
  for_each = { events = aws_sqs_queue.events.arn, dlq = aws_sqs_queue.events_dlq.arn }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [each.value]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "events" {
  queue_url = aws_sqs_queue.events.id
  policy    = data.aws_iam_policy_document.sqs_tls_only["events"].json
}

resource "aws_sqs_queue_policy" "events_dlq" {
  queue_url = aws_sqs_queue.events_dlq.id
  policy    = data.aws_iam_policy_document.sqs_tls_only["dlq"].json
}
