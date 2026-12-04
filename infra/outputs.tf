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
output "ingress_host" { value = "${aws_api_gateway_rest_api.ingress.id}.execute-api.${var.region}.amazonaws.com" }
output "ingress_path" { value = "/${aws_api_gateway_stage.v1.stage_name}/${aws_api_gateway_resource.v1.path_part}/${aws_api_gateway_resource.events.path_part}" }
output "ingress_api_key_secret_arn" { value = aws_secretsmanager_secret.ingress_api_key.arn }
output "ingress_force_failure" { value = var.ingress_force_failure }
output "events_queue_url" { value = aws_sqs_queue.events.id }
output "events_dlq_url" { value = aws_sqs_queue.events_dlq.id }
output "publisher_function" { value = aws_lambda_function.publisher.function_name }
output "consumer_function" { value = aws_lambda_function.consumer.function_name }
output "events_table" { value = aws_dynamodb_table.events.name }
output "vpc_id" { value = aws_vpc.main.id }
output "public_subnet_id" { value = aws_subnet.public.id }
output "private_subnet_ids" { value = aws_subnet.private[*].id }
output "broker_security_group_id" { value = aws_security_group.broker.id }
