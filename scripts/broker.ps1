<#
.SYNOPSIS
  Start, stop, inspect or tunnel to the Solace broker EC2 instance (D-002: stop when idle).
.EXAMPLE
  ./scripts/broker.ps1 status
  ./scripts/broker.ps1 stop
  ./scripts/broker.ps1 tunnel   # Broker Manager/SEMP at http://localhost:8080 (needs Session Manager plugin)
.NOTES
  The Elastic IP and EBS volumes keep billing while the instance is stopped.
#>
param(
  [Parameter(Mandatory)][ValidateSet('start', 'stop', 'status', 'tunnel', 'bootstrap-log')][string]$Action,
  [int]$LocalPort = 8080
)
$ErrorActionPreference = 'Stop'
# Pick up tools installed after this shell started (terraform, session-manager-plugin).
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$infra = Join-Path $PSScriptRoot '..\infra'
$id = terraform -chdir="$infra" output -raw broker_instance_id
$region = terraform -chdir="$infra" output -raw region

switch ($Action) {
  'start' {
    aws ec2 start-instances --region $region --instance-ids $id --output text | Out-Null
    aws ec2 wait instance-running --region $region --instance-ids $id
    "Broker $id running. The container restarts automatically; allow ~2 minutes for it to become ready."
  }
  'stop' {
    aws ec2 stop-instances --region $region --instance-ids $id --output text | Out-Null
    aws ec2 wait instance-stopped --region $region --instance-ids $id
    "Broker $id stopped. Guaranteed messages stay on the spool volume."
  }
  'status' {
    aws ec2 describe-instances --region $region --instance-ids $id `
      --query 'Reservations[0].Instances[0].{State:State.Name,Type:InstanceType,PublicIp:PublicIpAddress,PrivateIp:PrivateIpAddress}' --output table
  }
  'tunnel' {
    if (-not (Get-Command session-manager-plugin -ErrorAction SilentlyContinue)) {
      throw 'Install the AWS Session Manager plugin first: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html'
    }
    "Forwarding http://localhost:$LocalPort -> broker 127.0.0.1:8080 (Ctrl+C to stop). User: admin; password in Secrets Manager."
    aws ssm start-session --region $region --target $id `
      --document-name AWS-StartPortForwardingSession `
      --parameters "portNumber=8080,localPortNumber=$LocalPort"
  }
  'bootstrap-log' {
    $cmd = aws ssm send-command --region $region --instance-ids $id --document-name AWS-RunShellScript `
      --parameters 'commands=["tail -n 60 /var/log/solace-bootstrap.log","docker ps --format \"{{.Names}} {{.Status}}\""]' `
      --query 'Command.CommandId' --output text
    Start-Sleep -Seconds 4
    aws ssm get-command-invocation --region $region --command-id $cmd --instance-id $id --query 'StandardOutputContent' --output text
  }
}
