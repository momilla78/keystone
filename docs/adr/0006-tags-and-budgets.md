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
- Four monthly budgets, with limits in one variable: the organization total, `automation`,
  `ml-sandbox` and `data-pipeline`. All of them write by email and, through a topic in their own
  account, to the Slack alerts Lambda. The organization total alerts at 100% of actual and of
  forecast spend, the others also at 80% of actual spend. Messages carry the subject, never the
  amounts.
- One workload gets an automatic stop. `data-pipeline` calls a model on Bedrock from a daily
  function, where a loop or an oversized batch is the realistic way to overspend. Above 100% of
  its actual budget, AWS Budgets attaches a deny-all policy to that function's role, and only to
  it. To undo it, detach the policy or reverse the action in the console, once the cause is
  understood. If nobody acts, AWS detaches it by itself when the next budget period starts.

## Consequences

- Spend has an owner and an early warning in every account, with no amount ever posted to chat.
- The stop is a backstop, not a limit: cost data lags by hours, so it fires after the money is
  spent, and it complements any limit inside the workload rather than replacing it. It also ends
  with the month: a workload that must stay stopped needs its schedule disabled too.
- The stop covers a role by name, created in another repository; renaming it there silently
  removes the protection.
- Tags reach Cost Explorer only after they are activated as cost allocation tags in Billing.
- The first two action-enabled budgets are free; this uses one.
