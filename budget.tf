# Budget alert for the automation account, where Cost Ledger runs a small
# recurring spend (Cost Explorer API calls, Lambda, EventBridge Scheduler).
# The limit leaves headroom above the expected spend: an early warning, not a cap.

resource "aws_budgets_budget" "automation_monthly" {
  provider     = aws.automation
  name         = "automation-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd.automation)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.org_alerts_automation.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.org_alerts_automation.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.org_alerts_automation.arn]
  }
}

# Budget for ml-sandbox, so instances left running after an experiment do not go
# unnoticed. Budgets publish only to a topic in their own account, so the topic is
# in ml-sandbox and the alerts Lambda in automation subscribes to it. The topic is
# in eu-central-1 even though the sandbox may also use eu-west-1: a cross-account
# Lambda subscription is made from the Lambda's account in the topic's Region, and
# the region lock keeps automation in eu-central-1.
locals {
  ml_sandbox_budget_topic = "arn:aws:sns:eu-central-1:${aws_organizations_account.workload["ml-sandbox"].id}:ml-sandbox-budget"
}

data "aws_iam_policy_document" "ml_sandbox_budget_topic" {
  statement {
    sid       = "BudgetsPublish"
    actions   = ["sns:Publish"]
    resources = [local.ml_sandbox_budget_topic]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [aws_organizations_account.workload["ml-sandbox"].id]
    }
  }

  statement {
    sid       = "AlertsLambdaSubscribes"
    actions   = ["sns:Subscribe"]
    resources = [local.ml_sandbox_budget_topic]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.automation.id}:root"]
    }
    condition {
      test     = "StringEquals"
      variable = "sns:Protocol"
      values   = ["lambda"]
    }
  }

  statement {
    sid       = "OwnerManages"
    actions   = ["sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe", "sns:ListSubscriptionsByTopic", "sns:DeleteTopic", "sns:TagResource", "sns:UntagResource", "sns:ListTagsForResource"]
    resources = [local.ml_sandbox_budget_topic]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.workload["ml-sandbox"].id}:root"]
    }
  }
}

resource "aws_sns_topic" "ml_sandbox_budget" {
  provider = aws.ml_sandbox
  name     = "ml-sandbox-budget"
  policy   = data.aws_iam_policy_document.ml_sandbox_budget_topic.json
  tags     = merge(local.org_alerts_tags, { Project = "ml-sandbox", Environment = "dev" })
}

resource "aws_lambda_permission" "org_alerts_from_ml_sandbox_budget" {
  provider      = aws.automation
  statement_id  = "FromMlSandboxBudgetTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.org_alerts.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.ml_sandbox_budget.arn
}

resource "aws_sns_topic_subscription" "org_alerts_ml_sandbox_budget" {
  provider   = aws.automation
  topic_arn  = aws_sns_topic.ml_sandbox_budget.arn
  protocol   = "lambda"
  endpoint   = aws_lambda_function.org_alerts.arn
  depends_on = [aws_lambda_permission.org_alerts_from_ml_sandbox_budget]
}

resource "aws_budgets_budget" "ml_sandbox_monthly" {
  provider     = aws.ml_sandbox
  name         = "ml-sandbox-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd.ml_sandbox)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.ml_sandbox_budget.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.ml_sandbox_budget.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.ml_sandbox_budget.arn]
  }
}

# Budget for data-pipeline: a daily Lambda and Amazon Bedrock calls, where a
# runaway loop or an oversized batch is the cost risk. Same wiring as the
# ml-sandbox budget: the topic sits in the workload account and the alerts
# Lambda in automation subscribes to it.
locals {
  data_pipeline_budget_topic = "arn:aws:sns:eu-central-1:${aws_organizations_account.workload["data-pipeline"].id}:data-pipeline-budget"

  # The daily function's role is created by the workload's own repository; this
  # configuration only needs its name for the automatic stop below.
  data_pipeline_daily_role = "data-pipeline-daily"

  data_pipeline_tags = { Project = "data-pipeline", Environment = "prod", Owner = "platform-team", ManagedBy = "terraform" }
}

data "aws_iam_policy_document" "data_pipeline_budget_topic" {
  statement {
    sid       = "BudgetsPublish"
    actions   = ["sns:Publish"]
    resources = [local.data_pipeline_budget_topic]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [aws_organizations_account.workload["data-pipeline"].id]
    }
  }

  statement {
    sid       = "AlertsLambdaSubscribes"
    actions   = ["sns:Subscribe"]
    resources = [local.data_pipeline_budget_topic]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.automation.id}:root"]
    }
    condition {
      test     = "StringEquals"
      variable = "sns:Protocol"
      values   = ["lambda"]
    }
  }

  statement {
    sid       = "OwnerManages"
    actions   = ["sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe", "sns:ListSubscriptionsByTopic", "sns:DeleteTopic", "sns:TagResource", "sns:UntagResource", "sns:ListTagsForResource"]
    resources = [local.data_pipeline_budget_topic]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.workload["data-pipeline"].id}:root"]
    }
  }
}

resource "aws_sns_topic" "data_pipeline_budget" {
  provider = aws.data_pipeline
  name     = "data-pipeline-budget"
  policy   = data.aws_iam_policy_document.data_pipeline_budget_topic.json
  tags     = merge(local.org_alerts_tags, { Project = "data-pipeline", Environment = "prod" })
}

resource "aws_lambda_permission" "org_alerts_from_data_pipeline_budget" {
  provider      = aws.automation
  statement_id  = "FromDataPipelineBudgetTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.org_alerts.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.data_pipeline_budget.arn
}

resource "aws_sns_topic_subscription" "org_alerts_data_pipeline_budget" {
  provider   = aws.automation
  topic_arn  = aws_sns_topic.data_pipeline_budget.arn
  protocol   = "lambda"
  endpoint   = aws_lambda_function.org_alerts.arn
  depends_on = [aws_lambda_permission.org_alerts_from_data_pipeline_budget]
}

resource "aws_budgets_budget" "data_pipeline_monthly" {
  provider     = aws.data_pipeline
  name         = "data-pipeline-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd.data_pipeline)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  tags = local.data_pipeline_tags

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.data_pipeline_budget.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.data_pipeline_budget.arn]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.identity_center_user.email]
    subscriber_sns_topic_arns  = [aws_sns_topic.data_pipeline_budget.arn]
  }
}

# Automatic stop for data-pipeline: above 100% of the actual monthly budget, AWS
# Budgets itself attaches a deny-all policy to the role of the daily function, so it
# can call nothing (no model, no S3, no Slack). A backstop to any limit inside the
# workload, slower (cost data lags by hours), and limited to this one role: the rest
# of the organization and the other budgets are untouched. To undo: detach the
# policy from the role (or "Reverse" the action in the Budgets console) once the
# cause is understood. It does not last: if nobody acts, AWS detaches the policy when
# the next month starts. To keep the workload stopped, disable its schedule too.
resource "aws_iam_policy" "data_pipeline_deny_all" {
  provider    = aws.data_pipeline
  name        = "data-pipeline-budget-stop"
  description = "Attached by AWS Budgets when data-pipeline-monthly is exceeded"
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Sid = "BudgetExceeded", Effect = "Deny", Action = "*", Resource = "*" }]
  })
  tags = local.data_pipeline_tags
}

data "aws_iam_policy_document" "data_pipeline_budget_action_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [aws_organizations_account.workload["data-pipeline"].id]
    }
  }
}

resource "aws_iam_role" "data_pipeline_budget_action" {
  provider           = aws.data_pipeline
  name               = "data-pipeline-budget-action"
  assume_role_policy = data.aws_iam_policy_document.data_pipeline_budget_action_trust.json
  tags               = local.data_pipeline_tags
}

data "aws_iam_policy_document" "data_pipeline_budget_action" {
  statement {
    sid       = "AttachOnlyTheStopPolicyToTheDailyRole"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${aws_organizations_account.workload["data-pipeline"].id}:role/${local.data_pipeline_daily_role}"]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = [aws_iam_policy.data_pipeline_deny_all.arn]
    }
  }
}

resource "aws_iam_role_policy" "data_pipeline_budget_action" {
  provider = aws.data_pipeline
  name     = "attach-stop-policy"
  role     = aws_iam_role.data_pipeline_budget_action.id
  policy   = data.aws_iam_policy_document.data_pipeline_budget_action.json
}

resource "aws_budgets_budget_action" "data_pipeline_stop" {
  provider           = aws.data_pipeline
  budget_name        = aws_budgets_budget.data_pipeline_monthly.name
  action_type        = "APPLY_IAM_POLICY"
  approval_model     = "AUTOMATIC"
  notification_type  = "ACTUAL"
  execution_role_arn = aws_iam_role.data_pipeline_budget_action.arn

  action_threshold {
    action_threshold_type  = "PERCENTAGE"
    action_threshold_value = 100
  }

  definition {
    iam_action_definition {
      policy_arn = aws_iam_policy.data_pipeline_deny_all.arn
      roles      = [local.data_pipeline_daily_role]
    }
  }

  subscriber {
    subscription_type = "EMAIL"
    address           = var.identity_center_user.email
  }

  subscriber {
    subscription_type = "SNS"
    address           = aws_sns_topic.data_pipeline_budget.arn
  }

  depends_on = [aws_iam_role_policy.data_pipeline_budget_action]
}
