# One aliased provider per member account, each assuming the account's
# OrganizationAccountAccessRole from the management account. This is the
# standard (if repetitive) Terraform pattern for cross-account resources —
# a provider block can't select its assume_role target dynamically inside a
# for_each, so these are written out explicitly.

provider "aws" {
  alias  = "web_frontend"
  region = "eu-central-1"
  assume_role {
    role_arn = "arn:aws:iam::${aws_organizations_account.workload["web-frontend"].id}:role/OrganizationAccountAccessRole"
  }
}

provider "aws" {
  alias  = "data_pipeline"
  region = "eu-central-1"
  assume_role {
    role_arn = "arn:aws:iam::${aws_organizations_account.workload["data-pipeline"].id}:role/OrganizationAccountAccessRole"
  }
}

# ml-sandbox may also run in eu-west-1 (see the region lock in scp.tf), but
# everything this configuration creates there (budget, budget topic, IAM)
# belongs in eu-central-1, next to the alerts Lambda.
provider "aws" {
  alias  = "ml_sandbox"
  region = "eu-central-1"
  assume_role {
    role_arn = "arn:aws:iam::${aws_organizations_account.workload["ml-sandbox"].id}:role/OrganizationAccountAccessRole"
  }
}

provider "aws" {
  alias  = "dns"
  region = "eu-central-1"
  assume_role {
    role_arn = "arn:aws:iam::${aws_organizations_account.dns.id}:role/OrganizationAccountAccessRole"
  }
}

provider "aws" {
  alias  = "automation"
  region = "eu-central-1"
  assume_role {
    role_arn = "arn:aws:iam::${aws_organizations_account.automation.id}:role/OrganizationAccountAccessRole"
  }
}
