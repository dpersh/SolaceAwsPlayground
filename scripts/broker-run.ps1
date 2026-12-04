<#
.SYNOPSIS
  Run a broker/*.py script ON the broker host through SSM Run Command (no tunnel, no SSH).
  The script is sent base64-encoded; secrets are read on the instance and never sent from here.
.EXAMPLE
  ./scripts/broker-run.ps1 broker/configure_vpn.py --dry-run
  ./scripts/broker-run.ps1 broker/configure_vpn.py
  ./scripts/broker-run.ps1 broker/m1_verify.py publish 1
  ./scripts/broker-run.ps1 broker/m1_verify.py list
.NOTES
  Windows may block .ps1 files (execution policy). Either run
  `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once, or paste the body below.
#>
param(
  [Parameter(Mandatory, Position = 0)][string]$Script,
  [Parameter(ValueFromRemainingArguments)][string[]]$ScriptArgs = @()
)
$ErrorActionPreference = 'Stop'
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
$infra = Join-Path $PSScriptRoot '..\infra'
$id = terraform -chdir="$infra" output -raw broker_instance_id
$region = terraform -chdir="$infra" output -raw region

foreach ($a in $ScriptArgs) { if ($a -notmatch '^[A-Za-z0-9._#/ -]*$') { throw "Unsupported character in argument: $a" } }
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $Script)))
$argLine = ($ScriptArgs | ForEach-Object { "'$_'" }) -join ' '
$remote = "echo $b64 | base64 -d > /tmp/pg-script.py && python3 /tmp/pg-script.py $argLine; rc=`$?; rm -f /tmp/pg-script.py; exit `$rc"
$params = @{ commands = @($remote); executionTimeout = @('300') } | ConvertTo-Json -Compress
$paramFile = New-TemporaryFile
Set-Content -Path $paramFile -Value $params -Encoding ascii
try {
  $cmd = aws ssm send-command --region $region --instance-ids $id --document-name AWS-RunShellScript `
    --parameters "file://$paramFile" --query Command.CommandId --output text
} finally { Remove-Item $paramFile }

# Plain-text queries only: on Windows PowerShell 5.1, non-ASCII script output (emoji, CJK) made the
# CLI's JSON unparseable for ConvertFrom-Json and the poll loop never ended (observed M2).
$deadline = (Get-Date).AddSeconds(330)
do {
  Start-Sleep -Seconds 3
  $status = aws ssm get-command-invocation --region $region --command-id $cmd --instance-id $id --query Status --output text 2>$null
} while ((-not $status -or $status -in 'Pending', 'InProgress', 'Delayed') -and (Get-Date) -lt $deadline)

aws ssm get-command-invocation --region $region --command-id $cmd --instance-id $id --query StandardOutputContent --output text
$err = aws ssm get-command-invocation --region $region --command-id $cmd --instance-id $id --query StandardErrorContent --output text
if ($err -and $err -ne 'None') { Write-Warning $err }
"[$status] command $cmd on $id"
if ($status -ne 'Success') { exit 1 }
