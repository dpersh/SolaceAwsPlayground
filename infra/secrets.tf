# Broker admin password. The value lives in Secrets Manager and in local Terraform
# state (git-ignored). It is never output and never placed in user data.
resource "random_password" "broker_admin" {
  length  = 32
  special = false # avoids quoting issues in shell/SEMP; 32 alphanumerics is ~190 bits
}

resource "aws_secretsmanager_secret" "broker_admin" {
  name                    = "${var.prefix}/broker/admin"
  description             = "Solace broker admin (management) password. Username: admin."
  recovery_window_in_days = 0 # sandbox: delete immediately on teardown
}

resource "aws_secretsmanager_secret_version" "broker_admin" {
  secret_id     = aws_secretsmanager_secret.broker_admin.id
  secret_string = random_password.broker_admin.result
}
