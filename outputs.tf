output "workload_account_ids" {
  description = "AWS account IDs, keyed by workload name"
  value       = { for k, a in aws_organizations_account.workload : k => a.id }
}

output "automation_account_id" {
  value = aws_organizations_account.automation.id
}

output "dns_account_id" {
  value = aws_organizations_account.dns.id
}
