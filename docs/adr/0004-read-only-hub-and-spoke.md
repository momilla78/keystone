# 0004 — A read-only hub and spoke for automation, cut to what is read

**Status:** accepted

## Context

A cost and inventory job (Cost Ledger, in [Ephemeris](https://github.com/momilla78/ephemeris))
has to read every account in the organization. Running it in the management account would give
an automated job the most powerful credentials there are; giving it a key per account would
bring back long-lived credentials.

## Decision

- The job runs in the `automation` account (the hub) under `CostLedgerExecutionRole`.
- Each spoke account has an `OrgAutomationReadOnly` role, from one module, that trusts only the
  automation account. Its inline policy allows exactly what the job reads:
  `tag:GetResources`, `route53:ListHostedZones` and `route53:ListResourceRecordSets`.
- The management account has `OrgCostReadOnly`, trusted only by the execution role, with
  billing reads (`ce:GetCostAndUsage`, `GetCostForecast`, `GetDimensionValues`, `GetTags`,
  budgets view) and `organizations:ListAccounts`. Cost Explorer's organization-wide view is
  only available from the payer account, so this one role there is unavoidable; it can change
  nothing.

The spoke roles started from the managed `ReadOnlyAccess` policy, the obvious choice. It was cut
down because "read-only" in AWS includes `s3:GetObject` and `ssm:GetParameter`: enough to
download any object and to read encrypted parameters such as a workload's webhook. Read-only
is not the same as harmless.

## Consequences

- A compromise of the hub exposes resource names, tags and DNS records, not data or secrets.
- A new need is added to the module as a named action, reviewed like any other change, never by
  going back to a managed read-all policy.
- The trust is on the automation account as a whole; which identity in it may assume the role
  is decided by that identity's own policy. Removing a spoke role before removing the account
  from the job's inventory makes the job fail every run on that account: the order matters.
