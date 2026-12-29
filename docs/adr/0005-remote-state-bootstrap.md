# 0005 — Remote state, created by a bootstrap with local state

**Status:** accepted

## Context

The state of this configuration describes the whole organization. On a laptop it can be lost,
it cannot be shared, and two applies can run at once. An S3 backend with locking fixes this, but
the bucket and the lock table must exist before the configuration that uses them: a
chicken-and-egg problem.

## Decision

A separate configuration, `bootstrap/`, creates the state bucket (versioned, encrypted, public
access blocked) and an on-demand DynamoDB lock table. It keeps its own state locally: it runs
once, holds two resources, and if its state were lost both could be imported again in a minute.
The main configuration uses them through `backend.tf`.

No secret is ever written to the state: the Slack webhook lives in SSM Parameter Store and is
read by the Lambda at runtime.

## Consequences

- The organization's state is durable, versioned (a bad apply can be rolled back to the previous
  object) and locked against concurrent runs.
- Backend blocks cannot use variables: the bucket name appears in two files and must match.
- Since 1.3.0 the state is also locked with a file in S3 (`use_lockfile`, Terraform 1.11+). The
  table is kept for the transition and goes in a later version.
- CI never touches the backend: it runs `init -backend=false` and `validate`.
