# 0005 — Remote state, created by a bootstrap with local state

**Status:** accepted

## Context

The state of this configuration describes the whole organization. On a laptop it can be lost,
it cannot be shared, and two applies can run at once. An S3 backend with locking fixes this, but
the bucket must exist before the configuration that uses them: a
chicken-and-egg problem.

## Decision

A separate configuration, `bootstrap/`, creates the state bucket (versioned, encrypted, public
access blocked). It keeps its own state locally: it runs
once, and if its state were lost the bucket could be imported again in a minute. The main
configuration uses it through `backend.tf`, with a lock file next to the state (`use_lockfile`).

No secret is ever written to the state: the Slack webhook lives in SSM Parameter Store and is
read by the Lambda at runtime.

## Consequences

- The organization's state is durable, versioned (a bad apply can be rolled back to the previous
  object) and locked against concurrent runs.
- Backend blocks cannot use variables: the bucket name appears in two files and must match.
- The lock needs Terraform 1.11 or later. Until 1.4.0 a DynamoDB table held it too.
- CI never touches the backend: it runs `init -backend=false` and `validate`.
