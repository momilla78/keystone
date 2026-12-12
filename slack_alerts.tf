# Alerts on Slack that do not depend on any workstation being on. A monitor that
# runs on a laptop cannot see a root sign-in while the laptop is closed: this is
# the part that must fire anyway, from inside the organization.
#
#   S3 (org trail, us-east-1) ─► EventBridge (management) ─► EventBridge (automation) ─┐
#   automation budget, alarms ─► SNS (automation) ──────────────────────────────────────┼─► Lambda ─► Slack
#   weekly schedule ────────────────────────────────────────────────────────────────────┘
#
# The management account holds only what the trail bucket forces there: a rule that
# forwards "a log file landed". Why not SNS, the obvious choice: a cross-account
# Lambda subscription has to be requested from the Lambda's account in the topic's
# Region, which the region lock forbids. Why the org budget stays on email: AWS
# Budgets cannot publish to a topic in another account.
#
# The webhook is not managed here, or it would sit in the state in clear. It goes
# into SSM by hand, see the README.

locals {
  org_alerts_name      = "org-alerts"
  org_alerts_role_name = "org-alerts-lambda"
  org_alerts_webhook   = "/org-alerts/slack-webhook"

  org_alerts_tags = {
    Project     = "org-alerts"
    Environment = "shared"
    Owner       = "platform-team"
    ManagedBy   = "terraform"
  }

  # Messages name accounts: account ids stay out of Slack.
  org_account_names = merge(
    { for name, account in aws_organizations_account.workload : account.id => name },
    {
      (var.management_account_id)               = "management"
      (aws_organizations_account.automation.id) = "automation"
      (aws_organizations_account.dns.id)        = "dns"
    },
  )
}

# --- the function, in automation ---------------------------------------------

data "aws_iam_policy_document" "org_alerts_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "org_alerts" {
  provider           = aws.automation
  name               = local.org_alerts_role_name
  assume_role_policy = data.aws_iam_policy_document.org_alerts_assume.json
  tags               = local.org_alerts_tags
}

data "aws_iam_policy_document" "org_alerts_permissions" {
  statement {
    sid       = "ReadTrailLogs"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.cloudtrail.arn}/AWSLogs/${aws_organizations_organization.this.id}/*"]
  }

  statement {
    sid       = "ReadWebhook"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:eu-central-1:${aws_organizations_account.automation.id}:parameter${local.org_alerts_webhook}"]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.org_alerts.arn}:*"]
  }
}

resource "aws_iam_role_policy" "org_alerts" {
  provider = aws.automation
  name     = "org-alerts"
  role     = aws_iam_role.org_alerts.id
  policy   = data.aws_iam_policy_document.org_alerts_permissions.json
}

resource "aws_cloudwatch_log_group" "org_alerts" {
  provider          = aws.automation
  name              = "/aws/lambda/${local.org_alerts_name}"
  retention_in_days = 30
  tags              = local.org_alerts_tags
}

data "archive_file" "org_alerts" {
  type        = "zip"
  source_file = "${path.module}/lambda/org_alerts/handler.py"
  output_path = "${path.module}/.terraform/org_alerts.zip"
}

resource "aws_lambda_function" "org_alerts" {
  provider         = aws.automation
  function_name    = local.org_alerts_name
  role             = aws_iam_role.org_alerts.arn
  runtime          = "python3.12"
  handler          = "handler.handler"
  filename         = data.archive_file.org_alerts.output_path
  source_code_hash = data.archive_file.org_alerts.output_base64sha256
  timeout          = 60
  memory_size      = 128
  tags             = local.org_alerts_tags

  environment {
    variables = {
      WEBHOOK_PARAMETER = local.org_alerts_webhook
      TRAIL_REGION      = "us-east-1"
      ACCOUNT_NAMES     = jsonencode(local.org_account_names)
    }
  }

  depends_on = [aws_cloudwatch_log_group.org_alerts, aws_iam_role_policy.org_alerts]
}

# --- log files, from management to automation ---------------------------------

locals {
  # CloudTrail/ and not CloudTrail-Digest/: digests hold no events, and they are
  # four times as many files.
  org_alerts_trail_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["Object Created"]
    detail = {
      bucket = { name = [aws_s3_bucket.cloudtrail.id] }
      object = { key = [{ wildcard = "AWSLogs/${aws_organizations_organization.this.id}/*/CloudTrail/*" }] }
    }
  })
  automation_default_bus = "arn:aws:events:eu-central-1:${aws_organizations_account.automation.id}:event-bus/default"
}

resource "aws_s3_bucket_notification" "cloudtrail" {
  bucket      = aws_s3_bucket.cloudtrail.id
  eventbridge = true
}

data "aws_iam_policy_document" "org_alerts_forward_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "org_alerts_forward_permissions" {
  statement {
    actions   = ["events:PutEvents"]
    resources = [local.automation_default_bus]
  }
}

resource "aws_iam_role" "org_alerts_forward" {
  name               = "org-alerts-forward"
  assume_role_policy = data.aws_iam_policy_document.org_alerts_forward_assume.json
  tags               = local.org_alerts_tags
}

resource "aws_iam_role_policy" "org_alerts_forward" {
  name   = "put-on-automation-bus"
  role   = aws_iam_role.org_alerts_forward.id
  policy = data.aws_iam_policy_document.org_alerts_forward_permissions.json
}

resource "aws_cloudwatch_event_rule" "org_alerts_forward" {
  name          = "org-alerts-forward"
  description   = "Forwards new org trail log files to the automation account"
  event_pattern = local.org_alerts_trail_pattern
  tags          = local.org_alerts_tags
}

resource "aws_cloudwatch_event_target" "org_alerts_forward" {
  rule     = aws_cloudwatch_event_rule.org_alerts_forward.name
  arn      = local.automation_default_bus
  role_arn = aws_iam_role.org_alerts_forward.arn

  depends_on = [aws_cloudwatch_event_bus_policy.automation_default]
}

data "aws_iam_policy_document" "automation_default_bus" {
  statement {
    sid       = "ManagementForwardsTrailFiles"
    actions   = ["events:PutEvents"]
    resources = [local.automation_default_bus]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.org_alerts_forward.arn]
    }
  }
}

resource "aws_cloudwatch_event_bus_policy" "automation_default" {
  provider       = aws.automation
  event_bus_name = "default"
  policy         = data.aws_iam_policy_document.automation_default_bus.json
}

resource "aws_cloudwatch_event_rule" "org_alerts_trail" {
  provider      = aws.automation
  name          = "org-alerts-trail"
  description   = "New org trail log file, forwarded from the management account"
  event_pattern = local.org_alerts_trail_pattern
  tags          = local.org_alerts_tags
}

resource "aws_cloudwatch_event_target" "org_alerts_trail" {
  provider = aws.automation
  rule     = aws_cloudwatch_event_rule.org_alerts_trail.name
  arn      = aws_lambda_function.org_alerts.arn
}

resource "aws_lambda_permission" "org_alerts_trail" {
  provider      = aws.automation
  statement_id  = "FromTrailRule"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.org_alerts.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.org_alerts_trail.arn
}

# The org-wide budget, in the management account. Email only: Budgets cannot
# publish across accounts, and a topic here could not reach the Lambda (see the
# top of this file). An org that already has one adopts it with an import block
# instead of creating a second.
resource "aws_budgets_budget" "org_total" {
  name         = "org-total"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd.org_total)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.identity_center_user.email]
  }
}

# --- SNS in automation: its own budget and the alarms --------------------------

data "aws_iam_policy_document" "org_alerts_automation_topic" {
  statement {
    sid       = "BudgetsAndAlarmsPublish"
    actions   = ["sns:Publish"]
    resources = ["arn:aws:sns:eu-central-1:${aws_organizations_account.automation.id}:${local.org_alerts_name}"]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com", "cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [aws_organizations_account.automation.id]
    }
  }

  statement {
    sid       = "OwnerManages"
    actions   = ["sns:GetTopicAttributes", "sns:SetTopicAttributes", "sns:Subscribe", "sns:ListSubscriptionsByTopic", "sns:DeleteTopic", "sns:TagResource", "sns:UntagResource", "sns:ListTagsForResource"]
    resources = ["arn:aws:sns:eu-central-1:${aws_organizations_account.automation.id}:${local.org_alerts_name}"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${aws_organizations_account.automation.id}:root"]
    }
  }
}

resource "aws_sns_topic" "org_alerts_automation" {
  provider = aws.automation
  name     = local.org_alerts_name
  policy   = data.aws_iam_policy_document.org_alerts_automation_topic.json
  tags     = local.org_alerts_tags
}

resource "aws_sns_topic_subscription" "org_alerts_automation" {
  provider  = aws.automation
  topic_arn = aws_sns_topic.org_alerts_automation.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.org_alerts.arn
}

resource "aws_lambda_permission" "org_alerts_from_automation" {
  provider      = aws.automation
  statement_id  = "FromAutomationTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.org_alerts.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.org_alerts_automation.arn
}

# --- alarms ------------------------------------------------------------------

# Cost Ledger lives in its own repository (Ephemeris), so its function is named,
# not referenced. Rename it there and "not running" fires here: the safe direction.
resource "aws_cloudwatch_metric_alarm" "cost_ledger_errors" {
  provider            = aws.automation
  alarm_name          = "cost-ledger-errors"
  alarm_description   = "Cost Ledger failed: costs and inventory may be stale"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = "cost-ledger" }
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.org_alerts_automation.arn]
  tags                = local.org_alerts_tags
}

resource "aws_cloudwatch_metric_alarm" "cost_ledger_not_running" {
  provider            = aws.automation
  alarm_name          = "cost-ledger-not-running"
  alarm_description   = "Cost Ledger has not run for over a day: schedule stopped or function removed"
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = "cost-ledger" }
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.org_alerts_automation.arn]
  tags                = local.org_alerts_tags
}

# The trail writes every few minutes, so a quiet function means the chain from the
# bucket has broken and sign-ins would pass unseen.
resource "aws_cloudwatch_metric_alarm" "org_alerts_silent" {
  provider            = aws.automation
  alarm_name          = "org-alerts-silent"
  alarm_description   = "AWS alerts have received no CloudTrail log files for over a day: sign-ins would go unseen"
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = local.org_alerts_name }
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.org_alerts_automation.arn]
  tags                = local.org_alerts_tags
}

# --- weekly line --------------------------------------------------------------

# A silent channel means either nothing happened or the webhook was revoked, and
# nothing else can tell those apart, since an error here has nowhere to be sent.
resource "aws_cloudwatch_event_rule" "org_alerts_heartbeat" {
  provider            = aws.automation
  name                = "org-alerts-heartbeat"
  description         = "Weekly proof that the AWS alerts channel still works"
  schedule_expression = "cron(0 7 ? * MON *)"
  tags                = local.org_alerts_tags
}

resource "aws_cloudwatch_event_target" "org_alerts_heartbeat" {
  provider = aws.automation
  rule     = aws_cloudwatch_event_rule.org_alerts_heartbeat.name
  arn      = aws_lambda_function.org_alerts.arn
  input    = jsonencode({ heartbeat = true })
}

resource "aws_lambda_permission" "org_alerts_heartbeat" {
  provider      = aws.automation
  statement_id  = "FromWeeklySchedule"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.org_alerts.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.org_alerts_heartbeat.arn
}
