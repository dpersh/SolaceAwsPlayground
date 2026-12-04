data "aws_partition" "current" {}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "broker" {
  name               = "${var.prefix}-broker"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# Session Manager access (no SSH, no inbound ports).
resource "aws_iam_role_policy_attachment" "broker_ssm" {
  role       = aws_iam_role.broker.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Least privilege: read only the broker admin secret; write only to the broker log group.
data "aws_iam_policy_document" "broker_runtime" {
  statement {
    sid     = "ReadBrokerSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    resources = concat(
      [aws_secretsmanager_secret.broker_admin.arn],
      [for s in aws_secretsmanager_secret.broker_client : s.arn],
      [aws_secretsmanager_secret.ingress_api_key.arn],
    )
  }
  statement {
    sid       = "WriteBrokerLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.broker.arn}:*"]
  }
}

resource "aws_iam_role_policy" "broker_runtime" {
  name   = "broker-runtime"
  role   = aws_iam_role.broker.id
  policy = data.aws_iam_policy_document.broker_runtime.json
}

resource "aws_iam_instance_profile" "broker" {
  name = "${var.prefix}-broker"
  role = aws_iam_role.broker.name
}
