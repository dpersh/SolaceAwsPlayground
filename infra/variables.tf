variable "expected_account_id" {
  description = "The only AWS account (project) this configuration may touch."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.expected_account_id))
    error_message = "expected_account_id must be a 12-digit AWS account ID."
  }
}

variable "expected_region" {
  description = "The project's selected Region (AWS Settings > View all projects > Overview > Additional Info > Region)."
  type        = string
  default     = "us-east-2"
}

variable "region" {
  description = "Region to deploy into. Must equal expected_region (Region guard)."
  type        = string
  default     = "us-east-2"
  validation {
    condition     = var.region == var.expected_region
    error_message = "region must equal expected_region: this project only allows its selected Region."
  }
}

variable "prefix" {
  description = "Resource name prefix."
  type        = string
  default     = "solace-playground"
}

variable "vpc_cidr" {
  description = "CIDR of the dedicated sandbox VPC."
  type        = string
  default     = "10.40.0.0/16"
}

variable "broker_instance_type" {
  description = "Broker EC2 type. Solace needs >= 2 vCPU and 3.4 GiB plus OS (D-002)."
  type        = string
  default     = "m7i-flex.large"
  validation {
    condition     = contains(["m7i-flex.large", "c7i-flex.large"], var.broker_instance_type)
    error_message = "Only Free-plan types that fit the Solace minimum are allowed."
  }
}

variable "solace_image" {
  description = "Pinned Solace PubSub+ Standard image (tag + digest). 10.26.0.9280 = lts as of 2026-11-24."
  type        = string
  default     = "solace/solace-pubsub-standard:10.26.0.9280@sha256:376a4846b235af42325f42e4cd013540ef38eb3a310a1bd52b2ce47b724742b1"
}

variable "root_volume_gib" {
  description = "Root EBS volume size (OS + Docker image)."
  type        = number
  default     = 20
}

variable "spool_volume_gib" {
  description = "Separate EBS volume for /var/lib/solace (message spool + config). Survives instance replacement."
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention."
  type        = number
  default     = 7
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget alert threshold. Alerts do not cap spend."
  type        = number
  default     = 20
}

variable "ingress_force_failure" {
  description = "SANDBOX FAULT INJECTION. true = ingress integration targets a non-existent queue, so every delivery returns 502. Default false."
  type        = bool
  default     = false
}

variable "ingress_extra_allowed_cidrs" {
  description = "Extra public CIDRs allowed to call the ingress API besides the broker EIP (e.g. an operator IP for a test). Keep empty."
  type        = list(string)
  default     = []
}

variable "budget_alert_email" {
  description = "Email for budget alerts. Empty = no budget is created."
  type        = string
  default     = ""
}
