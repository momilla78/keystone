terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

variable "automation_account_id" {
  description = "AWS account ID of the automation (Shared Services) account allowed to assume this role"
  type        = string
}

variable "role_name" {
  type    = string
  default = "OrgAutomationReadOnly"
}

data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.automation_account_id}:root"]
    }
  }
}

resource "aws_iam_role" "readonly" {
  name               = var.role_name
  assume_role_policy = data.aws_iam_policy_document.trust.json

  tags = {
    Purpose = "cross-account-readonly-for-automation"
  }
}

# Exactly what Cost Ledger reads (tagged resource inventory and DNS records),
# nothing more. A managed read-all policy such as ReadOnlyAccess would include
# s3:Get* and ssm:Get*: enough to download any bucket object and to read
# SecureString parameters such as a workload's Slack webhook. A new need is
# added here as a named action, never by going back to a managed read-all policy.
data "aws_iam_policy_document" "inventory" {
  statement {
    sid = "CostLedgerInventory"
    actions = [
      "tag:GetResources",
      "route53:ListHostedZones",
      "route53:ListResourceRecordSets",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "inventory" {
  name   = "cost-ledger-inventory"
  role   = aws_iam_role.readonly.id
  policy = data.aws_iam_policy_document.inventory.json
}

output "role_arn" {
  value = aws_iam_role.readonly.arn
}
