# Changelog

## 1.4.1

- Alerts: turning off the email fallback, its topic, the alarms or the permissions of the alert
  function is now reported too, and so is a change to the permissions on the directory of SSO users.
- The closing hint no longer calls an alert about a root key expected.
- Personal data check: a term with accents is found whatever its case.

## 1.4.0

- The state is locked only with a file in S3: the DynamoDB table, deprecated in Terraform, is gone.
  Coming from an older version: first go through 1.3.0, then run `terraform init -reconfigure` in the
  root (the plan must show no changes), and only after that apply `bootstrap/`, which deletes the
  table.

## 1.3.1

- `scripts/check-not-ignored.sh` also fails on a file that `.gitignore` excludes but git tracks.
- Personal data check: compiled files are read too.
- Dependabot proposes updates to the actions and the providers once a month.

## 1.3.0

- Terraform 1.11 or later (was 1.5.7), CI on 1.17.3. It reads Identity Center profiles in the
  backend, so credentials no longer have to be exported into the shell.
- The state is locked with a file in S3 (`use_lockfile`) next to the DynamoDB table. After the
  update run `terraform init -reconfigure`: the plan must show no changes.

## 1.2.0

- Alerts: changes that weaken a guardrail, open a way in or touch the alert chain itself are
  reported, and so are roles opened to an account outside the organization.
- Alerts: one message per log file, at most 10 events, what succeeded first, in plain words; one
  retry when Slack asks to slow down.
- Alerts: a second way out by email (`org-alerts-fallback`) for when the Lambda fails or goes
  quiet.
- New RCP `identity-perimeter`: member roles cannot be assumed from outside the organization.
- `region-lock`: outside eu-central-1 the alerts role can only read S3 objects.
- The organization budget reaches Slack too, and also warns on actual spend.
- Trail bucket: only `org-trail` writes to it, and old versions are deleted.
- Cost permissions the job never used are gone from its two roles.
- Deployment: the organization is adopted with an `import` block, since `terraform import` cannot
  run before the accounts exist; `role_name` is ignored after an import.
- Docs: the automatic stop ends when the next budget period starts.
- CI: every action pinned to a commit.

## 1.1.1

- `region-lock` exempts `cloudfront-keyvaluestore:*`, a global service like CloudFront, in both
  statements.

## 1.1.0

- Centralized root access for the organization: new member accounts are born without root
  credentials.
- `core-guardrails` also denies `account:CloseAccount`: a member account cannot close itself.
- Workloads can opt out of standing SSO access (`standing_access = false`) and get it for one
  change through `temporary_admin_access`.
- AWS provider `~> 6.0` in the root configuration and the bootstrap.

## 1.0.0 — initial public release

First public version of Keystone: an AWS Organizations landing zone with two OUs and five member
accounts, SCP guardrails (core guardrails and a region lock), IAM Identity Center, an
organization trail, read-only hub-and-spoke roles for Cost Ledger, four budgets with one
automatic stop, Slack alerts from the trail with their tests, a remote state bootstrap,
architecture decision records and a rollout plan.
