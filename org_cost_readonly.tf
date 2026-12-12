# Read-only, cost-only role in the management account, assumable only by
# CostLedgerExecutionRole (automation account). This is the AWS-documented
# way to get organization-wide Cost Explorer data (GROUP BY LINKED_ACCOUNT)
# from a member account — Cost Explorer's org-wide view is only available
# from the management/payer account itself, there is no delegated-admin
# mechanism for the standard ce:GetCostAndUsage/GetCostForecast APIs (that
# exists only for the separate "Cost Optimization Hub" feature).
#
# Scope is billing read-only, plus one more read: organizations:ListAccounts,
# so Cost Ledger can report an account of the organization that its own
# inventory does not name. Listing only: nothing here can change the organization.

data "aws_iam_policy_document" "org_cost_readonly_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.cost_ledger_execution.arn]
    }
  }
}

resource "aws_iam_role" "org_cost_readonly" {
  name               = "OrgCostReadOnly"
  assume_role_policy = data.aws_iam_policy_document.org_cost_readonly_trust.json

  tags = {
    Purpose = "org-wide cost/forecast data for Cost Ledger"
  }
}

data "aws_iam_policy_document" "org_cost_readonly_permissions" {
  statement {
    effect = "Allow"
    actions = [
      "ce:GetCostAndUsage",
      "ce:GetCostForecast",
      "ce:GetDimensionValues",
      "ce:GetTags",
      "budgets:ViewBudget",
      "budgets:DescribeBudgets",
    ]
    resources = ["*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["organizations:ListAccounts"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "org_cost_readonly" {
  name   = "cost-explorer-readonly"
  role   = aws_iam_role.org_cost_readonly.id
  policy = data.aws_iam_policy_document.org_cost_readonly_permissions.json
}
