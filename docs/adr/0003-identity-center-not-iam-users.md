# 0003 — IAM Identity Center for people, no IAM users

**Status:** accepted

## Context

IAM users in each account mean a password and often an access key per person per account,
stored in config files, rotated by hand if at all, and still valid after the person leaves
unless someone remembers to remove them. Access keys are the most common way AWS accounts are
compromised.

IAM Identity Center gives one sign-in for every account in the organization, short-lived
credentials for the console and the CLI, and permission sets defined once and assigned per
account.

## Decision

- One Identity Center user for the administrator, and two permission sets: `ProjectAdmin`
  (AdministratorAccess, 4-hour sessions) and `AutomationReadOnly` (ReadOnlyAccess, 1 hour).
- `ProjectAdmin` is assigned on every account, the management account included, so
  administering the organization needs no static key either. The exception is a workload
  declared with `standing_access = false`, for data nobody should touch day to day: it gets
  the assignment only for the apply that names it in `temporary_admin_access`, and the next
  plain apply removes it.
- Centralized root access is on: accounts created after it have no root password and no
  recovery by email, so the root user is not a second way in.
- The management account keeps one IAM user for break-glass only: console password and MFA, no
  access key. It is the way back in if Identity Center is unavailable or misconfigured.
- Its username differs from the Identity Center username on purpose: the two live in different
  directories behind different sign-in pages, and a shared name makes people type the wrong
  password on the wrong page.
- Member accounts cannot create IAM users or keys at all (ADR 0002).

## Consequences

- No long-lived credential exists for a person in any member account.
- Removing a forgotten temporary assignment needs no memory: the default is empty. Credentials
  already issued last until their session ends (4 hours at most).
- The CLI uses `aws sso login` and named profiles; scripts that expected keys in
  `~/.aws/credentials` must move to profiles or roles.
- The Identity Center instance is enabled outside Terraform and its home Region cannot be
  changed later: the configuration targets it through a dedicated provider in `eu-central-1`.
- A team setup needs groups and narrower permission sets per OU; with one administrator this
  configuration does not need them yet.
