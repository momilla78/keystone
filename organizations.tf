# To adopt an organization that already exists instead of creating one, import it
# before the first apply:
#   terraform import aws_organizations_organization.this o-exampleorgid
resource "aws_organizations_organization" "this" {
  # This list fully replaces whatever was set before (Terraform doesn't
  # merge it) — must include every principal already enabled, not just the
  # ones this config cares about, or apply silently disables the rest.
  aws_service_access_principals = [
    "cloudtrail.amazonaws.com",
    "sso.amazonaws.com",
    "member.org.stacksets.cloudformation.amazonaws.com",
    "account.amazonaws.com",
    "iam.amazonaws.com",
  ]
  enabled_policy_types = ["SERVICE_CONTROL_POLICY"]
  feature_set          = "ALL"
}

# Centralized root access: member accounts created from now on have no root
# password and cannot recover one by email. Accounts that already exist keep their
# root credentials until these are deleted one by one.
resource "aws_iam_organizations_features" "root_access" {
  enabled_features = ["RootCredentialsManagement"]

  depends_on = [aws_organizations_organization.this]
}

resource "aws_organizations_organizational_unit" "workloads" {
  name      = "Workloads"
  parent_id = var.org_root_id
}

resource "aws_organizations_organizational_unit" "shared_services" {
  name      = "Shared Services"
  parent_id = var.org_root_id
}
