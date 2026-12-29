terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

# AWS Organizations' control plane lives in us-east-1 regardless of where
# resources are used day-to-day.
provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      ManagedBy = "terraform"
      Repo      = "keystone"
    }
  }
}

# The IAM Identity Center instance has eu-central-1 as its home Region
# (enabled outside Terraform) — sso-admin and identitystore calls must
# target that Region.
provider "aws" {
  alias  = "identity_center"
  region = "eu-central-1"
}
