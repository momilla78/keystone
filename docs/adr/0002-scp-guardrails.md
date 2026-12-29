# 0002 — Guardrails as SCPs, and one RCP, at the root

**Status:** accepted

## Context

Some rules must hold even for an administrator of a member account: the audit trail stays on,
accounts stay in the organization and are not closed from inside, nobody creates credentials that outlive a session, and
resources stay in the Regions the organization has agreed to use. IAM policies cannot guarantee
this, because whoever administers an account can change its IAM policies.

Service control policies are evaluated before any IAM policy of a member account and cannot be
changed from inside it. They never apply to the management account.

## Decision

Two SCPs, attached at the root so they cover both OUs and every future account:

- `core-guardrails` denies stopping, deleting or updating CloudTrail trails, leaving the
  organization, closing the account itself (`account:CloseAccount`), and `iam:CreateUser`, `CreateAccessKey`, `CreateLoginProfile`,
  `UpdateLoginProfile`. People come in through Identity Center, automation through roles
  (ADR 0003); without this deny, a stolen session could mint an access key and keep access
  after the session ends.
- `region-lock` denies every regional action outside `eu-central-1`. Global services (IAM,
  Organizations, Route 53, CloudFront and its KeyValueStore, Budgets, Cost Explorer, STS, Identity Center…) are
  exempted with `not_actions`, and so are ACM and KMS, because a CloudFront certificate must be
  issued in us-east-1. Exceptions are as narrow as the need:
  - `ml-sandbox` gets its own statement allowing `eu-central-1` and `eu-west-1`, not every
    Region;
  - one role, `org-alerts-lambda`, may read the trail bucket in us-east-1. A statement of its
    own denies it everything but `s3:GetObject` outside eu-central-1, so the exemption does not
    grow with the role's policy;
  - in `data-pipeline`, Bedrock evaluations routed by an EU cross-Region inference profile are
    allowed in the other EU Regions; the call itself still has to start in eu-central-1.

One resource control policy (RCP), also at the root. An SCP limits what the organization's own
principals do; it says nothing about an outside principal that a role trusts by mistake.
`identity-perimeter` denies `sts:AssumeRole` on every member role to anyone outside the
organization, whatever the role's trust policy says. AWS services are left out, or no Lambda
could start.

## Consequences

- Rules hold for every member account, including accounts created later, with no per-account
  setup.
- A member account can still be closed from the management account
  (`organizations:CloseAccount`); no SCP can cover that.
- The management account is outside every SCP and RCP: it runs nothing, and its own access is through
  Identity Center plus a break-glass user. There an alert is the only control, so every change
  to a guardrail is reported in Slack, legitimate ones included.
- A partner that must assume a role from its own account needs an explicit exception in
  `identity-perimeter`. SAML and OIDC federation is not covered, only reported.
- SCPs and RCPs fail closed and have no dry run. A new deny can break a working workload; changes are
  tried on one account or a test OU first (see [rollout](../rollout.md)). Each exception is a
  condition with a comment explaining why it exists.
- The credential-creation deny is also an alert source: an attempt shows up in Slack as
  "blocked".
