# The IAM Identity Center instance is enabled once per organization, from the
# console, and is not managed here. This creates the administrator's user and
# two permission sets: full access on each member account, and a read-only one
# reserved for the automation account's own users and roles.

data "aws_ssoadmin_instances" "this" {
  provider = aws.identity_center
}

resource "aws_identitystore_user" "admin" {
  provider          = aws.identity_center
  identity_store_id = tolist(data.aws_ssoadmin_instances.this.identity_store_ids)[0]

  display_name = "${var.identity_center_user.given_name} ${var.identity_center_user.family_name}"
  user_name    = var.identity_center_user.username

  name {
    given_name  = var.identity_center_user.given_name
    family_name = var.identity_center_user.family_name
  }

  emails {
    value   = var.identity_center_user.email
    primary = true
  }
}

resource "aws_ssoadmin_permission_set" "admin" {
  provider         = aws.identity_center
  name             = "ProjectAdmin"
  description      = "Full access to a single member account"
  instance_arn     = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  session_duration = "PT4H"
}

resource "aws_ssoadmin_managed_policy_attachment" "admin" {
  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn
  managed_policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_ssoadmin_permission_set" "readonly" {
  provider         = aws.identity_center
  name             = "AutomationReadOnly"
  description      = "Read-only permission set, for the automation account's own users/roles"
  instance_arn     = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  session_duration = "PT1H"
}

resource "aws_ssoadmin_managed_policy_attachment" "readonly" {
  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.readonly.arn
  managed_policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# The administrator gets ProjectAdmin on every workload account and on the
# shared services accounts. A workload with standing_access = false gets it only
# while named in temporary_admin_access, for an account that should hold data
# nobody touches day to day, such as long-term archives.
resource "aws_ssoadmin_account_assignment" "workload_admin" {
  for_each = {
    for name, workload in var.workloads : name => workload
    if workload.standing_access || contains(var.temporary_admin_access, name)
  }

  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn

  principal_id   = aws_identitystore_user.admin.user_id
  principal_type = "USER"

  target_id   = aws_organizations_account.workload[each.key].id
  target_type = "AWS_ACCOUNT"
}

resource "aws_ssoadmin_account_assignment" "automation_admin" {
  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn

  principal_id   = aws_identitystore_user.admin.user_id
  principal_type = "USER"

  target_id   = aws_organizations_account.automation.id
  target_type = "AWS_ACCOUNT"
}

resource "aws_ssoadmin_account_assignment" "dns_admin" {
  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn

  principal_id   = aws_identitystore_user.admin.user_id
  principal_type = "USER"

  target_id   = aws_organizations_account.dns.id
  target_type = "AWS_ACCOUNT"
}

# SSO access to the management account too, so that administering the
# organization needs no static access key. A break-glass IAM user with a
# console password and MFA, and no access key, stays as the emergency path.
resource "aws_ssoadmin_account_assignment" "management_admin" {
  provider           = aws.identity_center
  instance_arn       = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  permission_set_arn = aws_ssoadmin_permission_set.admin.arn

  principal_id   = aws_identitystore_user.admin.user_id
  principal_type = "USER"

  target_id   = aws_organizations_organization.this.master_account_id
  target_type = "AWS_ACCOUNT"
}
