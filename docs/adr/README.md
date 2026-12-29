# Architecture decision records

One file per decision that shaped Keystone: the context, what was decided, and what it costs.

| # | Decision |
|---|---|
| [0001](0001-one-account-per-workload.md) | One AWS account per workload, grouped in two OUs |
| [0002](0002-scp-guardrails.md) | Guardrails as SCPs, and one RCP, at the root |
| [0003](0003-identity-center-not-iam-users.md) | IAM Identity Center for people, no IAM users |
| [0004](0004-read-only-hub-and-spoke.md) | A read-only hub and spoke for automation, cut to what is read |
| [0005](0005-remote-state-bootstrap.md) | Remote state, created by a bootstrap with local state |
| [0006](0006-tags-and-budgets.md) | Tags and a budget per account, one automatic stop |
