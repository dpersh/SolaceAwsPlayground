# Non-secret identifiers only.
output "region" { value = var.region }
output "broker_instance_id" { value = aws_instance.broker.id }
output "broker_public_ip" { value = aws_eip.broker.public_ip }
output "broker_private_ip" { value = aws_instance.broker.private_ip }
output "broker_az" { value = local.broker_az }
output "broker_admin_secret_arn" { value = aws_secretsmanager_secret.broker_admin.arn }
output "broker_client_secret_arns" { value = { for k, s in aws_secretsmanager_secret.broker_client : k => s.arn } }
output "broker_log_group" { value = aws_cloudwatch_log_group.broker.name }
output "solace_image" { value = var.solace_image }
output "vpc_id" { value = aws_vpc.main.id }
output "public_subnet_id" { value = aws_subnet.public.id }
output "private_subnet_ids" { value = aws_subnet.private[*].id }
output "broker_security_group_id" { value = aws_security_group.broker.id }
