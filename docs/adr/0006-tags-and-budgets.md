# 0006 — Tags and a budget per account, one automatic stop

**Status:** accepted

## Context

Separate accounts already split the bill (ADR 0001). What is still missing is who owns each
line, and someone hearing about it before the invoice does. Budgets notify; they do not stop
anything unless an action is attached.

## Decision

- Every account carries `Project`, `Environment`, `Owner` and `ManagedBy`, and so do the alert
  and budget resources in the member accounts. Resources created through the default
  (management) provider also get `ManagedBy` and `Repo` from its `default_tags`.
- Four monthly budgets, with limits in one variable: the organization total (email only, since
  Budgets cannot publish across accounts), `automation`, `ml-sandbox` and `data-pipeline`. The
  workload budgets alert at 80% and 100% of actual spend and at 100% of forecast, by email and
  through SNS to the Slack alerts Lambda. Messages carry the subject, never the amounts.
- One workload gets an automatic stop. `data-pipeline` calls a model on Bedrock from a daily
  function, where a loop or an oversized batch is the realistic way to overspend. Above 100% of
  its actual budget, AWS Budgets attaches a deny-all policy to that function's role, and only to
  it. Undoing it is a deliberate act: detach the policy, or reverse the action in the console,
  once the cause is understood.

## Consequences

- Spend has an owner and an early warning in every account, with no amount ever posted to chat.
- The stop is a backstop, not a limit: cost data lags by hours, so it fires after the money is
  spent, and it complements any limit inside the workload rather than replacing it.
- The stop covers a role by name, created in another repository; renaming it there silently
  removes the protection.
- Tags reach Cost Explorer only after they are activated as cost allocation tags in Billing.
- The first two action-enabled budgets are free; this uses one.
