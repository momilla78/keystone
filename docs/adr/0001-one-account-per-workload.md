# 0001 — One AWS account per workload, grouped in two OUs

**Status:** accepted

## Context

Running several workloads in one account means one bill with no owner per line, shared service
quotas, IAM policies that must carefully keep workloads apart, and a single blast radius: a
mistake or a leaked credential in one workload reaches all of them. Tags can split a bill, but
they are opt-in, easy to forget and cannot isolate permissions.

An AWS account is the strongest isolation boundary AWS offers, and with AWS Organizations it
costs nothing: accounts are free, billing is consolidated, and policies can be applied to groups
of accounts.

## Decision

Each workload gets its own account (`web-frontend`, `data-pipeline`, `ml-sandbox`), created by
Terraform from one map (`var.workloads`). Accounts that serve the whole organization live apart:
`automation` (scheduled jobs and alerts) and `dns` (the domain and its parent hosted zone, with
an NS delegation per workload rather than shared record access).

Two OUs, `Workloads` and `Shared Services`, are enough to attach policies by purpose. The
management account runs no workload: only billing, Organizations, Identity Center and the
organization trail.

Every account carries `prevent_destroy` and the same four tags (ADR 0006).

## Consequences

- Cost per workload is visible without any tagging discipline (Cost Explorer by linked account).
- A compromised or misconfigured workload cannot touch another one's resources.
- Each account has a root user and a root email to own: plus addressing
  (`aws+<name>@example.com`) keeps them in one monitored mailbox.
- Creating an account is quick, closing one is not: a closed account spends 90 days in a
  post-closure period before it is gone for good, and its root email cannot simply be reused.
  Accounts are created deliberately, never as scratch space.
- Cross-account wiring needs one provider block per account (see the README's limitations).
