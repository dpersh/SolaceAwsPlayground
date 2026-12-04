data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "broker" {
  name        = "${var.prefix}-broker"
  description = "Solace broker. No inbound in M1; admin via SSM port forwarding only."
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.prefix}-broker" }
}

# Outbound HTTPS only: SSM, Secrets Manager, CloudWatch Logs, package repos,
# Docker Hub, and (from M2) the API Gateway ingress endpoint.
resource "aws_vpc_security_group_egress_rule" "broker_https" {
  security_group_id = aws_security_group.broker.id
  description       = "HTTPS egress"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_cloudwatch_log_group" "broker" {
  name              = "/${var.prefix}/broker"
  retention_in_days = var.log_retention_days
}

# Separate spool/config volume so guaranteed messages survive container restarts
# and instance replacement.
resource "aws_ebs_volume" "spool" {
  availability_zone = local.broker_az
  size              = var.spool_volume_gib
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "${var.prefix}-broker-spool" }
}

resource "aws_instance" "broker" {
  ami                         = nonsensitive(data.aws_ssm_parameter.al2023.value)
  instance_type               = var.broker_instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.broker.id]
  iam_instance_profile        = aws_iam_instance_profile.broker.name
  associate_public_ip_address = true # needed for bootstrap until the EIP is associated

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers cannot reach IMDS
    http_endpoint               = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gib
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/broker-user-data.sh.tftpl", {
    region           = var.region
    spool_device     = "/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${replace(aws_ebs_volume.spool.id, "-", "")}"
    admin_secret_arn = aws_secretsmanager_secret.broker_admin.arn
    log_group        = aws_cloudwatch_log_group.broker.name
    solace_image     = var.solace_image
  })
  user_data_replace_on_change = true

  tags = { Name = "${var.prefix}-broker" }

  lifecycle {
    # Don't replace the broker every time AWS publishes a new AL2023 AMI.
    ignore_changes = [ami]
  }
}

resource "aws_volume_attachment" "spool" {
  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.spool.id
  instance_id                    = aws_instance.broker.id
  stop_instance_before_detaching = true
}

# Stable public egress IP for the M2 API Gateway resource-policy allowlist (D-004).
resource "aws_eip" "broker" {
  domain = "vpc"
  tags   = { Name = "${var.prefix}-broker" }
}

resource "aws_eip_association" "broker" {
  allocation_id = aws_eip.broker.id
  instance_id   = aws_instance.broker.id
}
