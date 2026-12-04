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

# Messaging client credentials (Solace client usernames in VPN "default").
#  - publisher: publisher Lambda (M4); may only publish demo/message/submitted/v1
#  - tester:    broker tooling / Try Me! / M1-M2 tests; demo/> publish+subscribe
# The broker config script reads them on the instance; the publisher password is
# later injected into the Lambda environment (D-005).
locals {
  broker_clients = toset(["publisher", "tester"])
}

resource "random_password" "broker_client" {
  for_each = local.broker_clients
  length   = 32
  special  = false
}

resource "aws_secretsmanager_secret" "broker_client" {
  for_each                = local.broker_clients
  name                    = "${var.prefix}/broker/client/${each.key}"
  description             = "Solace client password for client username pg-${each.key} (VPN default)."
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "broker_client" {
  for_each      = local.broker_clients
  secret_id     = aws_secretsmanager_secret.broker_client[each.key].id
  secret_string = random_password.broker_client[each.key].result
}
