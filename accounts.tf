# Creating an AWS account is not cleanly reversible (closing one has a
# 90-day waiting period), so these are protected against accidental
# `terraform destroy`.

resource "aws_organizations_account" "workload" {
  for_each = var.workloads

  name      = each.key
  email     = format(var.account_email_template, each.key)
  parent_id = aws_organizations_organizational_unit.workloads.id

  role_name = "OrganizationAccountAccessRole"

  tags = {
    Project     = each.key
    Environment = each.value.environment
    Owner       = "platform-team"
    ManagedBy   = "terraform"
  }

  # An account created after this is on is born without root credentials.
  depends_on = [aws_iam_organizations_features.root_access]

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name] # not readable after an import: without this, replacement
  }
}

resource "aws_organizations_account" "automation" {
  name      = "automation"
  email     = format(var.account_email_template, "automation")
  parent_id = aws_organizations_organizational_unit.shared_services.id

  role_name = "OrganizationAccountAccessRole"

  tags = {
    Project     = "automation"
    Environment = "shared"
    Owner       = "platform-team"
    ManagedBy   = "terraform"
  }

  # An account created after this is on is born without root credentials.
  depends_on = [aws_iam_organizations_features.root_access]

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name] # not readable after an import: without this, replacement
  }
}

# Owns only the domain registration and its parent hosted zone — no
# application resources. Each workload account that needs a subdomain gets an
# NS delegation record here instead of direct record access, so no single
# workload account ends up owning shared DNS for the others.
resource "aws_organizations_account" "dns" {
  name      = "dns"
  email     = format(var.account_email_template, "dns")
  parent_id = aws_organizations_organizational_unit.shared_services.id

  role_name = "OrganizationAccountAccessRole"

  tags = {
    Project     = "dns"
    Environment = "shared"
    Owner       = "platform-team"
    ManagedBy   = "terraform"
  }

  # An account created after this is on is born without root credentials.
  depends_on = [aws_iam_organizations_features.root_access]

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name] # not readable after an import: without this, replacement
  }
}
