# Rolling Keystone out in a company

Keystone is small on purpose: one administrator, three workloads, two shared accounts. This note
looks at it the way a programme would: what it takes to bring a company from "a few AWS accounts
nobody fully owns" to this structure, without breaking production on the way. It covers the
roles, the phases, the risks, and how progress would be measured.

## Who is involved

| Role | Does | Owns |
|---|---|---|
| Platform team | Writes and applies the Terraform, runs the migration waves | This repository, the management account, the break-glass procedure |
| Workload owners | Confirm what runs where, test after each wave, own their budget | Their account, its budget, its spend |
| Security | Agrees the guardrails and their exceptions, reads the alerts | SCP content, the alerts channel |
| Finance | Agrees budgets and the tagging scheme, reads the monthly view | Budget limits, cost allocation tags |
| Sponsor (CTO or head of engineering) | Settles trade-offs between speed and control | The decision to enforce |

## Phases

1. **Discovery, 2 weeks.** Inventory every existing account, its owner, its spend, the IAM users
   and access keys in it, and the Regions actually in use (Cost Explorer by Region and the
   trail, not memory). Output: an account map, a list of long-lived credentials, and the exact
   Region exceptions the region lock will need.
2. **Foundation, 2 weeks.** Bootstrap the state, adopt the organization (an `import` block),
   enable Identity Center, create the two OUs and the organization trail, and give every
   administrator Identity Center access to the management account. No SCP yet. Exit when
   nobody needs a static key to administer the organization.
3. **Guardrails on a test OU, 1–2 weeks.** Attach `core-guardrails` and `region-lock` to a test
   OU holding one sandbox account, then `identity-perimeter`; run each workload's deployment
   there. SCPs and RCPs have no dry run, so this is the dry run. Every new exception is written as a narrow condition with its reason.
4. **Migration waves, 1 week per wave.** Move accounts into the OUs one wave at a time, least
   critical first. Before each wave: replace the account's IAM users and keys with Identity
   Center and roles. After each wave: the owner confirms deployments and scheduled jobs work.
   New workloads get a new account from `var.workloads` rather than a corner of an old one.
5. **Enforcement.** Attach the SCPs and the RCP at the root, switch on the alerts and the budgets, delete the
   last access keys. From here an attempt to create one shows up in the alerts channel as
   "blocked".
6. **Steady state.** A weekly look at the alerts and budgets; a quarterly review of SCP
   exceptions, permission sets and the read-only spoke policy, each of which only ever grows by
   a named, reviewed change.

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| An SCP blocks a production workload | Medium | High | Test OU first (phase 3); waves; rollback is detaching one policy, done in minutes by the platform team |
| Importing the organization disables an integration | Low | High | `aws_service_access_principals` replaces the list: copy every principal already enabled into it before the first apply |
| Locked out of the management account | Low | Very high | Break-glass IAM user with MFA and no key, credentials held by two people, tested every quarter |
| An account created by mistake | Low | Medium | `prevent_destroy`, plan reviewed before apply; closing it takes a 90-day post-closure period |
| Root emails of new accounts land in someone's personal inbox | Medium | High | A shared, monitored mailbox with plus addressing; never a person's address |
| The identity perimeter cuts off a partner that assumes a role from its own account | Medium | High | List the roles that trust outside accounts in phase 1; test OU first; a named exception per partner |
| Teams keep using old access keys | High | Medium | Phase 4 replaces keys before each wave; the alerts show any new attempt |
| Budgets ignored because they arrive by email | Medium | Medium | Same alerts in a chat channel, subject only; the one high-risk workload gets an automatic stop |
| Identity Center home Region chosen in a hurry | Low | Medium | It cannot be moved later: decide it in phase 2 with the data residency requirements |

## Change management

- **Communication.** Each wave is announced a week ahead to its workload owners, with the date,
  what changes for them (sign-in page, CLI profiles), and who to call.
- **One change at a time.** An SCP change, a new account or a new exception is its own pull
  request with its reason in the description, reviewed by security for SCPs.
- **Rollback is planned, not improvised.** Detaching an SCP, reversing a budget action, and
  restoring the previous state object are written down before the wave that might need them.
- **Training.** One short session for engineers on `aws sso login` and profiles; the break-glass
  procedure for the platform team only.

## Measures of success

| Measure | Target |
|---|---|
| Accounts in an OU with both SCPs attached | 100% |
| IAM users with an access key in member accounts | 0 |
| Spend in accounts with a named owner and a budget | 100% |
| Time to provision a new workload account | Under a day, from request to first deploy |
| Alerts channel heartbeat missed | Never two weeks in a row |
| SCP exceptions without a written reason | 0 |
