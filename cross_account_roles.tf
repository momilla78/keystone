# One read-only role per member account, assumable only from the
# automation account.

module "readonly_web_frontend" {
  source                = "./modules/spoke_readonly_role"
  automation_account_id = aws_organizations_account.automation.id
  providers = {
    aws = aws.web_frontend
  }
}

module "readonly_data_pipeline" {
  source                = "./modules/spoke_readonly_role"
  automation_account_id = aws_organizations_account.automation.id
  providers = {
    aws = aws.data_pipeline
  }
}

module "readonly_ml_sandbox" {
  source                = "./modules/spoke_readonly_role"
  automation_account_id = aws_organizations_account.automation.id
  providers = {
    aws = aws.ml_sandbox
  }
}

module "readonly_dns" {
  source                = "./modules/spoke_readonly_role"
  automation_account_id = aws_organizations_account.automation.id
  providers = {
    aws = aws.dns
  }
}
