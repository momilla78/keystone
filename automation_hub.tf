# Trust the automation account itself (not one specific principal), same
# pattern as the spoke_readonly_role module — actual usage is controlled by
# which identities inside the account are granted sts:AssumeRole on this
# role's ARN via their own policy. The intended caller is the Cost Ledger
# Lambda's execution role, deployed from its own repository (Ephemeris).
# No IAM user is involved: a Lambda never needs one.
data "aws_iam_policy_document" "cost_ledger_execution_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.automation.id}:root"]
    }
  }
}

resource "aws_iam_role" "cost_ledger_execution" {
  provider           = aws.automation
  name               = "CostLedgerExecutionRole"
  assume_role_policy = data.aws_iam_policy_document.cost_ledger_execution_trust.json
}

data "aws_iam_policy_document" "cost_ledger_permissions" {
  statement {
    sid     = "AssumeSpokeReadOnlyRoles"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    resources = [
      module.readonly_web_frontend.role_arn,
      module.readonly_data_pipeline.role_arn,
      module.readonly_ml_sandbox.role_arn,
      module.readonly_dns.role_arn,
    ]
  }

  statement {
    sid       = "AssumeOrgCostReadOnly"
    effect    = "Allow"
    actions   = ["sts:AssumeRole"]
    resources = [aws_iam_role.org_cost_readonly.arn]
  }

  statement {
    sid    = "OwnAccountCostVisibility"
    effect = "Allow"
    actions = [
      "ce:GetCostAndUsage",
      "ce:GetCostForecast",
      "budgets:ViewBudget",
      "budgets:DescribeBudgets",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "cost_ledger_execution" {
  provider = aws.automation
  name     = "assume-spoke-readonly-roles"
  role     = aws_iam_role.cost_ledger_execution.id
  policy   = data.aws_iam_policy_document.cost_ledger_permissions.json
}
