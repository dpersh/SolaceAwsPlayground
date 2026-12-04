terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  # Local state on purpose (sandbox). terraform.tfstate holds generated secrets:
  # it is git-ignored and must never be committed or shared.
}

provider "aws" {
  region = var.region

  # Account guard: Terraform refuses to run against any other AWS account.
  allowed_account_ids = [var.expected_account_id]

  default_tags {
    tags = {
      Project     = var.prefix
      Environment = "sandbox"
      ManagedBy   = "terraform"
    }
  }
}
