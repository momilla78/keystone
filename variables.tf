variable "management_account_id" {
  description = "Account ID of the organization's management account"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "management_account_id must be a 12-digit AWS account ID."
  }
}

variable "org_root_id" {
  description = "Root ID of the organization (r-xxxx)"
  type        = string

  validation {
    condition     = can(regex("^r-[0-9a-z]{4,32}$", var.org_root_id))
    error_message = "org_root_id must look like r-xxxx."
  }
}

variable "account_email_template" {
  description = "Root email of each member account, as a format() template where %s is the account name. Plus addressing keeps one mailbox for all of them."
  type        = string
  default     = "aws+%s@example.com"

  validation {
    condition     = strcontains(var.account_email_template, "%s")
    error_message = "account_email_template must contain %s, the account name."
  }
}

variable "workloads" {
  description = "Workload accounts created under the Workloads OU, one account per workload. standing_access = false leaves an account with no SSO assignment (see temporary_admin_access)"
  type = map(object({
    environment     = string
    standing_access = optional(bool, true)
  }))
  default = {
    web-frontend = {
      environment = "prod"
    }
    data-pipeline = {
      environment = "prod"
    }
    ml-sandbox = {
      environment = "dev"
    }
  }
}

variable "temporary_admin_access" {
  description = "Workloads with standing_access = false that get ProjectAdmin for now. Pass it on the command line only for the change that needs it; the next plain apply removes the assignment"
  type        = set(string)
  default     = []
}

variable "identity_center_user" {
  description = "The administrator's IAM Identity Center user (the instance itself is enabled outside Terraform; this only creates the user). Keep the username different from any IAM user name: the two live in different directories behind different sign-in pages."
  type = object({
    username    = string
    email       = string
    given_name  = string
    family_name = string
  })
}

variable "monthly_budget_usd" {
  description = "Monthly cost budgets, in USD. Early warnings, not hard caps, except data_pipeline, which also triggers the automatic stop at 100%."
  type = object({
    org_total     = number
    automation    = number
    ml_sandbox    = number
    data_pipeline = number
  })
  default = {
    org_total     = 200
    automation    = 50
    ml_sandbox    = 100
    data_pipeline = 100
  }
}
