# Baseline guardrails, attached at the root so they cover both OUs.
# SCPs never restrict the management account itself, only member accounts.

data "aws_iam_policy_document" "guardrails" {
  statement {
    sid    = "DenyDisablingCloudTrail"
    effect = "Deny"
    actions = [
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "cloudtrail:UpdateTrail",
    ]
    resources = ["*"]
  }

  # A member account can neither leave nor close itself. It can still be closed
  # from the management account (organizations:CloseAccount), which no SCP covers.
  statement {
    sid    = "DenyLeavingOrganization"
    effect = "Deny"
    actions = [
      "organizations:LeaveOrganization",
      "account:CloseAccount",
    ]
    resources = ["*"]
  }

  # No long-lived credentials in member accounts: people come in through Identity
  # Center, automations through roles. Without this, a stolen SSO session could
  # create an IAM user with an access key and keep access after the session ends.
  # The management account is not affected (SCPs never apply to it), which is
  # where the break-glass user lives.
  statement {
    sid    = "DenyLongLivedIamCredentials"
    effect = "Deny"
    actions = [
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
    ]
    resources = ["*"]
  }
}

resource "aws_organizations_policy" "guardrails" {
  name    = "core-guardrails"
  type    = "SERVICE_CONTROL_POLICY"
  content = data.aws_iam_policy_document.guardrails.json
}

resource "aws_organizations_policy_attachment" "guardrails_root" {
  policy_id = aws_organizations_policy.guardrails.id
  target_id = var.org_root_id
}

# Region lock: only eu-central-1. The ml-sandbox account is left out of the first
# statement and gets its own, which adds eu-west-1 for experiments that need
# capacity or models not offered in eu-central-1.
#
# Global services are exempted everywhere via not_actions, since they have no
# Region to restrict. CloudFront KeyValueStore is global like CloudFront itself
# (one endpoint per account, signed with SigV4A), so its calls never carry an
# allowed Region and would otherwise be denied. ACM is included too: it's regional, but any CloudFront
# custom-domain certificate must be requested in us-east-1 specifically,
# regardless of where the rest of the workload's resources live.
# kms:* is exempted for the same reason: issuing that certificate needs several
# distinct KMS permissions (DescribeKey, CreateGrant and more) on the account's
# auto-created "aws/acm" key in us-east-1, and a narrow list of KMS actions
# breaks whenever ACM starts needing another one.
locals {
  global_actions = [
    "iam:*",
    "organizations:*",
    "route53:*",
    "route53domains:*",
    "cloudfront:*",
    "cloudfront-keyvaluestore:*",
    "waf:*",
    "wafv2:*",
    "support:*",
    "trustedadvisor:*",
    "budgets:*",
    "ce:*",
    "sts:*",
    "sso:*",
    "sso-directory:*",
    "identitystore:*",
    "globalaccelerator:*",
    "shield:*",
    "cloudtrail:*",
    "acm:*",
    "kms:*",
  ]
}

data "aws_iam_policy_document" "region_lock" {
  statement {
    sid         = "DenyOutsideAllowedRegion"
    effect      = "Deny"
    not_actions = local.global_actions
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = ["eu-central-1"]
    }

    condition {
      test     = "StringNotEquals"
      variable = "aws:PrincipalAccount"
      values   = [aws_organizations_account.workload["ml-sandbox"].id]
    }

    # The org trail bucket is in us-east-1 and this one role has to read it. An
    # exemption for a single role, whose own policy allows nothing but reading
    # those logs and its webhook, rather than an s3:* hole for every account.
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::${aws_organizations_account.automation.id}:role/${local.org_alerts_role_name}"]
    }

    # data-pipeline calls a model on Amazon Bedrock through an EU cross-Region
    # inference profile, which routes to other EU Regions. Bedrock evaluates the
    # foundation model in every destination Region with bedrock:InferenceProfileArn
    # set, so this exempts only those routed evaluations, only for Anthropic EU
    # profiles, only in data-pipeline. The originating call stays locked to
    # eu-central-1: the profile evaluation does not carry the key (AWS docs,
    # geographic cross-Region inference).
    condition {
      test     = "ArnNotLike"
      variable = "bedrock:InferenceProfileArn"
      values   = ["arn:aws:bedrock:*:${aws_organizations_account.workload["data-pipeline"].id}:inference-profile/eu.anthropic.*"]
    }
  }

  # The exemption above is for reading the logs in us-east-1 and nothing else, whatever
  # is attached to that role later.
  statement {
    sid         = "DenyOrgAlertsOutsideItsRegion"
    effect      = "Deny"
    not_actions = ["s3:GetObject"]
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = ["eu-central-1"]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::${aws_organizations_account.automation.id}:role/${local.org_alerts_role_name}"]
    }
  }

  # ml-sandbox gets two Regions, not every Region: leaving an account out of the
  # lock altogether would be the simpler rule and the weaker one.
  statement {
    sid         = "DenyMlSandboxOutsideItsRegions"
    effect      = "Deny"
    not_actions = local.global_actions
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = ["eu-central-1", "eu-west-1"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [aws_organizations_account.workload["ml-sandbox"].id]
    }
  }
}

resource "aws_organizations_policy" "region_lock" {
  name    = "region-lock-eu-central-1"
  type    = "SERVICE_CONTROL_POLICY"
  content = data.aws_iam_policy_document.region_lock.json
}

resource "aws_organizations_policy_attachment" "region_lock_root" {
  policy_id = aws_organizations_policy.region_lock.id
  target_id = var.org_root_id
}

# Resource control policy: no role of a member account can be assumed by a principal
# outside the organization, whatever its trust policy says. AWS services are left out,
# which includes IAM Roles Anywhere. RCPs, like SCPs, do not apply to the management
# account, and this one does not cover SAML and OIDC federation: those are only reported
# by org-alerts.
resource "aws_organizations_policy" "identity_perimeter" {
  name = "identity-perimeter"
  type = "RESOURCE_CONTROL_POLICY"
  content = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyAssumeRoleFromOutsideTheOrg"
      Effect    = "Deny"
      Principal = "*"
      Action    = "sts:AssumeRole"
      Resource  = "*"
      Condition = {
        StringNotEqualsIfExists = { "aws:PrincipalOrgID" = aws_organizations_organization.this.id }
        BoolIfExists            = { "aws:PrincipalIsAWSService" = "false" }
      }
    }]
  })

  depends_on = [aws_organizations_organization.this]
}

# Attached at the root. Like an SCP it has no dry run: try it on one account first.
resource "aws_organizations_policy_attachment" "identity_perimeter" {
  policy_id = aws_organizations_policy.identity_perimeter.id
  target_id = var.org_root_id
}
