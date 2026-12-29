# Keystone

Keystone is a Terraform configuration for a small AWS Organizations landing zone: one account
per workload under organizational units, service control policies as guardrails, IAM Identity
Center instead of IAM users, a read-only hub-and-spoke role model for automation, an
organization-wide CloudTrail, budgets with one automatic stop, and Slack alerts on the events
that must never go unseen.

The keystone is the stone at the top of an arch that holds the others in place: this is the base
every other workload stands on.

It is published to be read and validated, not applied as is: every account id, email and
bucket name is a variable or a placeholder (`111122223333`, `example.com`), and CI runs
`terraform validate` without credentials or a backend.

## Why it exists

A single AWS account shared by every project works until it doesn't: one bill with no owner per
line, one blast radius for every mistake, IAM users with long-lived keys, and no audit trail
anyone reads. Keystone is the step from there to a multi-account organization, with the
governance written down next to the code:

- **Isolation and cost ownership**: one account per workload, so spend, quotas and permissions
  separate by construction ([ADR 0001](docs/adr/0001-one-account-per-workload.md)).
- **Guardrails, not good intentions**: SCPs that member accounts cannot bypass, even with
  administrator access, and an RCP that closes every member role to outside accounts
  ([ADR 0002](docs/adr/0002-scp-guardrails.md)).
- **No long-lived credentials for people**: Identity Center sessions, a break-glass user kept
  for emergencies only ([ADR 0003](docs/adr/0003-identity-center-not-iam-users.md)).
- **Automation that can read, not write**: a hub account assumes narrow read-only roles in the
  spokes ([ADR 0004](docs/adr/0004-read-only-hub-and-spoke.md)).
- **State and cost hygiene**: remote state with locking
  ([ADR 0005](docs/adr/0005-remote-state-bootstrap.md)), tags and budgets per account
  ([ADR 0006](docs/adr/0006-tags-and-budgets.md)).

How it would be rolled out in a company with existing accounts and teams is in
[docs/rollout.md](docs/rollout.md).

## Architecture

```mermaid
flowchart TB
    subgraph ORG["Organization root — SCPs: core-guardrails, region-lock · RCP: identity-perimeter"]
        MGMT["management<br/>(payer, Organizations, Identity Center,<br/>org trail bucket, OrgCostReadOnly)"]
        subgraph WL["OU: Workloads"]
            WF["web-frontend<br/>prod"]
            DP["data-pipeline<br/>prod · budget stop"]
            ML["ml-sandbox<br/>dev · 2 Regions"]
        end
        subgraph SS["OU: Shared Services"]
            AUTO["automation<br/>(hub: Cost Ledger, org-alerts Lambda)"]
            DNS["dns<br/>(domain, parent hosted zone)"]
        end
    end

    AUTO -- "assume OrgAutomationReadOnly<br/>(3 read actions)" --> WF
    AUTO -- assume --> DP
    AUTO -- assume --> ML
    AUTO -- assume --> DNS
    AUTO -- "assume OrgCostReadOnly<br/>(cost read, ListAccounts)" --> MGMT
    MGMT -- "trail log files<br/>(EventBridge)" --> AUTO
```

| Layer | What | File |
|---|---|---|
| Organization | The organization (adopted, not created), two OUs, centralized root access: new accounts are born without root credentials | [`organizations.tf`](organizations.tf) |
| Accounts | Three workload accounts and two shared-services accounts, `prevent_destroy` | [`accounts.tf`](accounts.tf) |
| Guardrails | Two SCPs at the root: `core-guardrails` (trail, leaving or closing an account, long-lived IAM credentials) and `region-lock` (eu-central-1; ml-sandbox also eu-west-1). One RCP, `identity-perimeter`: no member role can be assumed from outside the organization | [`scp.tf`](scp.tf) |
| Identity | One administrator user, two permission sets, assignments on every account including management; a workload can opt out of standing access | [`identity_center.tf`](identity_center.tf) |
| Audit | Organization trail, multi-Region, log file validation, S3 bucket that only this trail can write to, 400-day expiry | [`cloudtrail.tf`](cloudtrail.tf) |
| Hub and spoke | `OrgAutomationReadOnly` in each spoke, `CostLedgerExecutionRole` in automation, `OrgCostReadOnly` in management | [`cross_account_roles.tf`](cross_account_roles.tf), [`modules/spoke_readonly_role/`](modules/spoke_readonly_role/main.tf), [`automation_hub.tf`](automation_hub.tf), [`org_cost_readonly.tf`](org_cost_readonly.tf) |
| Cost | Four monthly budgets, one budget action that stops the data pipeline | [`budget.tf`](budget.tf), [`slack_alerts.tf`](slack_alerts.tf) |
| Alerts | A Lambda in automation that posts to Slack: sign-ins, credential attempts, guardrail changes, roles opened to outside accounts, budgets, alarms, a weekly heartbeat. Email when the Lambda itself fails | [`slack_alerts.tf`](slack_alerts.tf), [`lambda/org_alerts/`](lambda/org_alerts/handler.py) |
| Plumbing | One aliased provider per member account | [`providers.tf`](providers.tf), [`cross_account_providers.tf`](cross_account_providers.tf) |
| State | S3 bucket and DynamoDB lock table, created by a separate local-state config | [`bootstrap/`](bootstrap/main.tf), [`backend.tf`](backend.tf) |

The hub is where [Ephemeris](https://github.com/momilla78/ephemeris) runs its **Cost Ledger**:
a daily Lambda in the automation account that assumes the spoke roles to collect cost and
inventory for the whole organization. Keystone owns the roles; Ephemeris owns the Lambda.

### Slack alerts

```
CloudTrail log file (S3, us-east-1) ─► EventBridge (management) ─► EventBridge (automation) ─┐
organization budget ────────────────► SNS (management, eu-central-1) ───────────────────────┤
automation budget, alarms ──────────► SNS (automation) ─────────────────────────────────────┤
ml-sandbox budget ──────────────────► SNS (ml-sandbox, eu-central-1) ───────────────────────┼─► Lambda ─► Slack
data-pipeline budget and its stop ──► SNS (data-pipeline, eu-central-1) ────────────────────┤
every Monday 07:00 UTC ─────────────────────────────────────────────────────────────────────┘

the Lambda fails or goes quiet ─────► SNS (automation, org-alerts-fallback) ─► email
```

| What arrives | Detail |
|---|---|
| Console sign-in of root or an IAM user, successful or failed, in any account and Region | Account by name (never the id), IP, MFA, time. Identity Center sign-ins stay quiet: they are the normal way in |
| Any attempt to create a long-lived IAM credential (`CreateUser`, `CreateAccessKey`, `CreateLoginProfile`, `UpdateLoginProfile`) | Who, for which user, in which account. In member accounts the SCP blocks it, so the message says "blocked": someone tried |
| Root calling the API with a long-lived access key (`AKIA…`) | One message per account per log file; the key id is never shown |
| Any change that weakens a guardrail or opens a way in: trail stopped, SCP or RCP detached, account closed, SSO access assigned, root sessions, a new identity provider… | The full list is `WATCHED_CHANGES` in the handler. A legitimate `terraform apply` is reported too: in the management account no SCP applies, so an alert is the only control |
| A change to the alert chain itself: its bucket, rules, Lambda, alarms, webhook | `CHAIN_CHANGES` in the handler, only for these resources |
| A role created or changed to trust an account outside the organization | A trust policy that cannot be read is reported too |
| Budget notifications (organization, automation, ml-sandbox, data-pipeline) | The subject only, never the amounts |
| Cost Ledger failing, or not running for two days | CloudWatch alarms |
| The alerts Lambda receiving no trail logs for over a day, or failing | **By email, not on Slack**: `org-alerts-silent` and `org-alerts-errors`. A log file still unread after two retries is mailed too, with its name |
| Every Monday | One line. **If it is missing, the webhook or the Lambda is broken** |

One log file makes one message, with at most 10 events and what succeeded first: a flood of
failed attempts cannot hide the one that worked.

The non-obvious choices:

- **The trail's log files are read instead of an EventBridge rule on sign-in events**: root
  sign-ins land in `us-east-1`, `us-east-2` or `us-west-2` and IAM ones in the Region of the
  sign-in page, and a rule only sees its own Region and account. The organization trail sees all.
- **EventBridge, not SNS, between management and automation**: a cross-account Lambda
  subscription must be made from the Lambda's account in the topic's Region, which the region
  lock forbids for us-east-1.
- **The region lock has one role-level exemption**, `org-alerts-lambda`, because the trail
  bucket is in us-east-1. Outside eu-central-1 the SCP leaves that role `s3:GetObject` only,
  whatever is attached to it later.
- **An alarm about the Lambda does not travel through the Lambda**: it goes to a second topic
  whose only subscriber is a mailbox.
- **The organization budget has its own topic, in the management account in eu-central-1**: AWS
  Budgets publishes only to a topic in its own account, and that is the one Region where the
  region lock lets the Lambda subscribe.
- **The webhook is never in Terraform**: it would sit in clear text in the state. It lives in
  SSM Parameter Store as a `SecureString`; the Lambda refuses any stored value that is not a
  `https://hooks.slack.com/services/` URL, escapes `&`, `<` and `>` in every log field (so a
  crafted user name cannot inject `<!channel>`), and never puts the URL in an error message.

## Requirements

- Terraform `>= 1.11` (CI pins 1.17.3), AWS provider `~> 6.0`, archive provider `~> 2.0`
- Python 3.12 to run the Lambda's tests (standard library only; `boto3` is stubbed)
- To apply for real: credentials for the management account (an Identity Center session), an
  IAM Identity Center instance already enabled with `eu-central-1` as its home Region, and the
  AWS CLI to store the Slack webhook

## Quick start: validate without an AWS account

```bash
git clone https://github.com/momilla78/keystone.git && cd keystone

terraform fmt -check -recursive
terraform init -backend=false && terraform validate
terraform -chdir=bootstrap init -backend=false && terraform -chdir=bootstrap validate

python3 -m unittest discover -s lambda/org_alerts -v
```

None of these calls AWS. This is exactly what CI runs.

## Configuration

Copy [`terraform.tfvars.example`](terraform.tfvars.example) to `terraform.tfvars` (gitignored)
and fill it in:

| Variable | Default | Meaning |
|---|---|---|
| `management_account_id` | — | 12-digit id of the management account (trail bucket name and policy, alert messages) |
| `org_root_id` | — | Root id of the organization, `r-xxxx`, where OUs and SCPs attach |
| `account_email_template` | `aws+%s@example.com` | Root email of each new account; `%s` becomes the account name |
| `workloads` | web-frontend, data-pipeline, ml-sandbox | Workload accounts, their `Environment` tag and `standing_access` (default `true`) |
| `temporary_admin_access` | `[]` | Workloads without standing access that get `ProjectAdmin` for one change |
| `identity_center_user` | — | The administrator's username, email and name |
| `monthly_budget_usd` | 200 / 50 / 100 / 100 | Monthly limits for org total, automation, ml-sandbox, data-pipeline |

Adding a workload is more than a map entry: it also needs an aliased provider in
`cross_account_providers.tf` and a spoke module in `cross_account_roles.tf` (providers cannot be
generated with `for_each`), plus its role ARN in `automation_hub.tf`.

The one value outside Terraform is the Slack webhook, stored by hand in the automation account,
without leaving it in the shell history:

```bash
read -rs "W?Paste the webhook: "; echo     # zsh; in bash: read -rsp "Paste the webhook: " W
aws ssm put-parameter --region eu-central-1 --overwrite \
  --name /org-alerts/slack-webhook --type SecureString --value "$W"
unset W
```

## Deployment

> Creating an AWS account is not cleanly reversible: closing one starts a 90-day waiting period.
> Read every `terraform plan` before `apply`. All accounts carry `prevent_destroy`.

1. **Remote state, once.** Pick a globally unique bucket name, set it in
   [`bootstrap/main.tf`](bootstrap/main.tf) and [`backend.tf`](backend.tf), then:
   ```bash
   terraform -chdir=bootstrap init && terraform -chdir=bootstrap apply
   ```
   The bootstrap keeps its own small state locally ([ADR 0005](docs/adr/0005-remote-state-bootstrap.md)).
2. **Adopt the organization.** It always exists before the first apply: `org_root_id` is
   required, and Identity Center is enabled in it by hand. Put its id in a temporary file,
   `import.tf`, that step 3 applies:
   ```hcl
   import {
     to = aws_organizations_organization.this
     id = "o-exampleorgid"
   }
   ```
   Not `terraform import`: before the accounts exist it stops with "Invalid provider
   configuration". The `aws_service_access_principals` list *replaces* what is enabled: add any
   principal the organization already uses before applying. An existing org-wide budget is adopted
   with the same kind of block in step 4 (id `<management account id>:<budget name>`).
3. **Accounts first.** The cross-account providers need the new account ids, which do not exist
   yet on a fresh organization:
   ```bash
   terraform init
   terraform apply -target=aws_organizations_account.workload \
     -target=aws_organizations_account.automation -target=aws_organizations_account.dns
   ```
   Then delete `import.tf`. Right after an account is created, assuming its `OrganizationAccountAccessRole` can fail with
   `AccessDenied` for a few minutes while IAM propagates: wait and retry.
4. **Everything else.**
   ```bash
   terraform plan    # read it
   terraform apply
   ```
5. **Confirm the email subscription** that AWS sends for `org-alerts-fallback`: until then the
   second way out is closed.
6. **Store the webhook** (see *Configuration*) and wait for Monday's heartbeat, or invoke the
   Lambda once with `{"heartbeat": true}`.

### What it costs to run

An estimate for a small organization at list prices, with light activity. Check the
[AWS pricing pages](https://aws.amazon.com/pricing/) before relying on it.

| Component | Cost |
|---|---|
| AWS Organizations, SCPs, IAM Identity Center | Free |
| Organization trail, management events | Free for the first copy of management events; S3 storage of the logs: cents a month |
| AWS Budgets | Free for budgets that only notify; the first two action-enabled budgets are free (one is used here) |
| Alerts: Lambda, EventBridge, SNS, CloudWatch Logs | Mostly within the free tier; cents a month beyond it |
| CloudWatch alarms (4) | Normally free: within the free tier of 10 standard alarms. About $0.10 each a month beyond it |
| State bucket and on-demand lock table | Cents a month |

Expected total: **under $1–2 a month**, dominated by log storage. The workloads' own
spend is what the budgets are for; Cost Ledger's spend is accounted for in Ephemeris.

## Testing

```bash
python3 -m unittest discover -s lambda/org_alerts -v   # 34 tests, no network
terraform validate                                     # root and bootstrap/, as in Quick start
```

The tests cover what can fail silently: which events produce a message, that account ids,
access key ids and amounts never reach Slack, that hostile log fields cannot inject a mention,
that a non-Slack webhook is refused, that a send error never contains the URL, that every watched
change produces a message and the same calls on other resources do not.

CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs
[`scripts/check-not-ignored.sh`](scripts/check-not-ignored.sh) first (no source file swallowed by
the blunt `*secret*`/`*password*`/`*.key` patterns in `.gitignore`), then `fmt`, `validate` for
both configurations, and the tests. [`public-check.yml`](.github/workflows/public-check.yml) scans
the whole history for personal data and credentials.

## Repository structure

```
.
├── *.tf                       root configuration (one concern per file, see Architecture)
├── terraform.tfvars.example   example inputs, invented values
├── bootstrap/                 state bucket and lock table (local state)
├── modules/spoke_readonly_role/  the read-only role created in each spoke
├── lambda/org_alerts/         Slack alerts Lambda and its tests
├── docs/adr/                  architecture decision records
├── docs/rollout.md            how to roll this out in a company
└── scripts/                   CI checks
```

## Known limitations

- **No dedicated log-archive or security-tooling account.** The trail bucket lives in the
  management account. AWS's reference architecture puts logs in a separate account that even
  administrators of the management account cannot easily alter; that is the next step at a
  larger scale, together with GuardDuty, Security Hub and AWS Config, which are not configured.
- **One administrator, no groups.** Identity Center has one user with `ProjectAdmin` everywhere.
  A team needs groups and narrower permission sets per OU.
- **Providers are written out per account.** Terraform cannot generate provider blocks with
  `for_each`, so a new workload touches three files.
- **Two-step first apply.** Accounts must exist before their providers can be configured
  (Deployment, step 3).
- **SCPs and RCPs have no dry run.** A change to `region-lock` or `identity-perimeter` is tested on one account or a test OU
  first; see [docs/rollout.md](docs/rollout.md).
- **The automatic stop depends on a name.** The budget action attaches its deny-all policy to a
  role called `data-pipeline-daily`, created by the workload's own repository. Rename it there
  and the action silently stops covering it.
- **The automatic stop ends with the month.** AWS detaches the policy when the next budget period
  starts; to keep the workload stopped, disable its schedule too.
- **The identity perimeter does not cover SAML and OIDC federation.** A new identity provider is
  only reported by the alerts.
- **Cost allocation tags need activating** in the Billing console; the tags set here do nothing
  in Cost Explorer until then.
- **Two locks.** The state is locked with a file in S3 (`use_lockfile`) and still with the
  DynamoDB table, which Terraform reports as deprecated: it goes in a later version.
- **Root credentials of older accounts.** Centralized root access only covers accounts created
  after it is enabled; accounts that already existed keep their root credentials until they are
  deleted one by one.
- **The management account is outside every guardrail.** Whoever administers it can close a
  member account, detach the policies or add an SSO assignment back, including on a workload
  without standing access. The alerts report it; nothing prevents it.
- Alerts arrive a few minutes late: the time CloudTrail takes to write a log file.

## Changelog

See [CHANGELOG.md](CHANGELOG.md). Versions follow semantic versioning.

## License and credit

MIT, see [LICENSE](LICENSE). Free to reuse; please credit **Keystone by momillalab**.
