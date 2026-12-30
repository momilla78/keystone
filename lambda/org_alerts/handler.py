"""Sends to Slack what must be known even when no workstation is on.

Three inputs:
  - an org trail log file landed in S3, through EventBridge: look for console
    sign-ins by root or by an IAM user (SSO sign-ins are a different identity type
    and stay out, since they are the normal way in), for any attempt to create
    long-lived IAM credentials (a user, an access key, a console password), for
    root using a long-lived access key, for changes to the guardrails themselves
    (WATCHED_CHANGES) and for roles opened to an account outside the organization
  - a CloudWatch alarm or an AWS Budgets notification, through SNS: pass on the
    headline
  - the weekly schedule: one line saying this channel is alive

Reading the logs rather than using an EventBridge rule is deliberate: root
sign-ins land in us-east-1, us-east-2 or us-west-2 and IAM ones in whichever
Region the sign-in page used, and a rule only sees its own Region and account.
The org trail sees all of them.

Messages name accounts instead of showing ids and carry no amounts. The webhook is
read from SSM at runtime, so it is in neither the code nor the terraform state.
"""

import gzip
import json
import os
import re
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone

import boto3

WEBHOOK_PARAMETER = os.environ.get("WEBHOOK_PARAMETER", "/org-alerts/slack-webhook")
WEBHOOK_PREFIX = "https://hooks.slack.com/services/"
TRAIL_REGION = os.environ.get("TRAIL_REGION", "us-east-1")
ACCOUNT_NAMES = json.loads(os.environ.get("ACCOUNT_NAMES", "{}"))
WATCHED_IDENTITIES = ("Root", "IAMUser")
HEARTBEAT = ("AWS alerts are active: this channel receives root and IAM sign-ins, IAM "
             "credentials created, guardrail changes, budgets and alarms.")
# Changes that switch a guardrail off or open a new way in. Organizations, Identity
# Center and the trail live in the management account, where no SCP applies: there an
# alert is the only control. A legitimate `terraform apply` is reported too.
# Each event has a title in plain words; the AWS name follows it in the text.
WATCHED_CHANGES = {
    "cloudtrail.amazonaws.com": {
        "StopLogging": "AWS activity log switched off",
        "DeleteTrail": "AWS activity log deleted",
        "UpdateTrail": "AWS activity log changed",
        "PutEventSelectors": "Changed what the AWS activity log records"},
    "organizations.amazonaws.com": {
        "AttachPolicy": "Guardrail attached to an account or a group",
        "DetachPolicy": "Guardrail detached from an account or a group",
        "UpdatePolicy": "Guardrail changed",
        "DeletePolicy": "Guardrail deleted",
        "DisablePolicyType": "Guardrails disabled for the whole organization",
        "CreateAccount": "New AWS account created",
        "InviteAccountToOrganization": "Outside account invited into the organization",
        "MoveAccount": "AWS account moved to another group",
        "CloseAccount": "AWS account closed",
        "RemoveAccountFromOrganization": "AWS account removed from the organization",
        "LeaveOrganization": "AWS account left the organization",
        "DeleteOrganization": "AWS organization deleted",
        "RegisterDelegatedAdministrator": "An account became an administrator of the organization",
        "PutResourcePolicy": "Changed who can manage the organization",
        "EnableAWSServiceAccess": "An AWS service got access to the organization",
        "DisableAWSServiceAccess": "An AWS service lost access to the organization"},
    "sso.amazonaws.com": {
        "CreateAccountAssignment": "SSO access to an account given to a user or a group",
        "AttachManagedPolicyToPermissionSet": "SSO permissions added",
        "PutInlinePolicyToPermissionSet": "SSO permissions changed",
        "AttachCustomerManagedPolicyReferenceToPermissionSet": "SSO permissions added",
        "UpdatePermissionSet": "Settings of an SSO role changed"},
    # The public API and the console write under two different sources.
    "identitystore.amazonaws.com": {
        "CreateUser": "New SSO user created",
        "UpdateUser": "SSO user changed",
        "CreateGroupMembership": "SSO user added to a group",
        "PutResourcePolicy": "Permissions on the directory of SSO users changed"},
    "sso-directory.amazonaws.com": {
        "CreateUser": "New SSO user created",
        "UpdateUser": "SSO user changed",
        "UpdatePassword": "Password of an SSO user changed",
        "AddMemberToGroup": "SSO user added to a group",
        "DeleteMfaDeviceForUser": "MFA device of an SSO user removed",
        "CompleteVirtualMfaDeviceRegistration": "New MFA device registered for an SSO user",
        "CompleteWebAuthnDeviceRegistration": "New security key registered for an SSO user"},
    "sts.amazonaws.com": {"AssumeRoot": "Root powers used on an account"},
    "iam.amazonaws.com": {
        "DisableOrganizationsRootCredentialsManagement":
            "Central control of root credentials disabled",
        "EnableOrganizationsRootSessions": "Central use of root powers enabled",
        "DeactivateMFADevice": "MFA device deactivated",
        "CreateServiceSpecificCredential": "New long-lived credential for a service",
        "CreateOpenIDConnectProvider": "New external sign-in system (OIDC) added",
        "CreateSAMLProvider": "New external sign-in system (SAML) added",
        "UpdateSAMLProvider": "External sign-in system (SAML) changed"},
    "rolesanywhere.amazonaws.com": {
        "CreateTrustAnchor": "New certificate authority trusted to enter AWS",
        "UpdateTrustAnchor": "Certificate authority trusted to enter AWS changed"},
    "signin.amazonaws.com": {"PasswordRecoveryRequested": "Password recovery requested"},
}
# The same, but only when the call touches this alert chain: the fields holding its name.
CHAIN_CHANGES = {
    "s3.amazonaws.com": (("bucketName",), {
        "DeleteBucket": "Bucket of the AWS log deleted",
        "PutBucketPolicy": "Permissions of the AWS log bucket changed",
        "DeleteBucketPolicy": "Permissions of the AWS log bucket deleted",
        "PutBucketLifecycle": "Retention of the AWS log files changed",
        "DeleteBucketLifecycle": "Retention of the AWS log files removed",
        "PutBucketNotification": "Link between the AWS log and these alerts changed",
        "PutBucketVersioning": "Versioning of the AWS log bucket changed"}),
    "events.amazonaws.com": (("name", "rule"), {
        "DisableRule": "Trigger of these alerts switched off",
        "DeleteRule": "Trigger of these alerts deleted",
        "PutRule": "Trigger of these alerts changed",
        "RemoveTargets": "Trigger of these alerts disconnected"}),
    "lambda.amazonaws.com": (("functionName",), {
        "UpdateFunctionCode": "Program that sends these alerts updated",
        "UpdateFunctionConfiguration": "Settings of the program that sends these alerts changed",
        "DeleteFunction": "Program that sends these alerts deleted",
        "PutFunctionConcurrency": "Execution limit of the program that sends these alerts changed",
        "RemovePermission": "Permission removed from the program that sends these alerts",
        "PutFunctionEventInvokeConfig": "Email for alerts that could not be sent changed",
        "UpdateFunctionEventInvokeConfig": "Email for alerts that could not be sent changed",
        "DeleteFunctionEventInvokeConfig": "Email for alerts that could not be sent removed"}),
    "sns.amazonaws.com": (("topicArn", "subscriptionArn"), {
        "DeleteTopic": "Channel of these alerts deleted",
        "SetTopicAttributes": "Settings of a channel of these alerts changed",
        "Unsubscribe": "Recipient of these alerts removed"}),
    "iam.amazonaws.com": (("roleName",), {
        "PutRolePolicy": "Permissions of the program that sends these alerts changed",
        "DeleteRolePolicy": "Permissions of the program that sends these alerts removed",
        "AttachRolePolicy": "Permissions of the program that sends these alerts changed",
        "DetachRolePolicy": "Permissions of the program that sends these alerts removed",
        "PutRolePermissionsBoundary": "Permissions of the program that sends these alerts limited",
        "UpdateAssumeRolePolicy": "Changed who can use the role of the program that sends these alerts",
        "DeleteRole": "Role of the program that sends these alerts deleted"}),
    "monitoring.amazonaws.com": (("alarmNames", "alarmName"), {
        "PutMetricAlarm": "Alarm that watches these alerts changed",
        "DeleteAlarms": "Alarm that watches these alerts deleted",
        "DisableAlarmActions": "Alarm that watches these alerts silenced"}),
    "ssm.amazonaws.com": (("name",), {
        "PutParameter": "Slack address of these alerts changed",
        "DeleteParameter": "Slack address of these alerts deleted"}),
}
TRUST_EVENTS = {"CreateRole": "assumeRolePolicyDocument", "UpdateAssumeRolePolicy": "policyDocument"}
# Long-lived credentials: an SCP denies them in member accounts, so in
# those an event here is an attempt that was blocked; in management it would succeed.
CREDENTIAL_TITLES = {
    "CreateUser": "New IAM user created",
    "CreateAccessKey": "New long-lived access key created",
    "CreateLoginProfile": "Console password created for an IAM user",
    "UpdateLoginProfile": "Console password changed for an IAM user"}
HINT = ("_Was it you, or was an apply running? Then it is expected, except for a root key. "
        "Otherwise open the AWS console and check now._")
MAX_ITEMS = 10
MAX_FIELD = 200
MAX_WAIT = 20

_webhook = None


class SendError(Exception):
    """A send that failed. The message never contains the webhook URL."""


def _get_webhook():
    global _webhook
    if _webhook is None:
        response = boto3.client("ssm").get_parameter(
            Name=WEBHOOK_PARAMETER, WithDecryption=True)
        _webhook = response["Parameter"]["Value"]
    return _webhook


def escape(text):
    """Log fields are attacker-controlled: a failed sign-in writes what it was given."""
    return str(text)[:MAX_FIELD].replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def post(text):
    webhook = _get_webhook()
    if not webhook.startswith(WEBHOOK_PREFIX):
        raise SendError("the stored webhook is not a Slack webhook")
    body = json.dumps({"text": text, "unfurl_links": False,
                       "unfurl_media": False}).encode("utf-8")
    request = urllib.request.Request(
        webhook, data=body, headers={"Content-Type": "application/json"})
    for last_try in (False, True):
        try:
            with urllib.request.urlopen(request, timeout=15):
                return
        except urllib.error.HTTPError as exc:
            message = "Slack answered HTTP {}".format(exc.code)
            wait = str((exc.headers or {}).get("Retry-After", ""))
            if exc.code == 429 and not last_try and wait.isdigit() and int(wait) <= MAX_WAIT:
                time.sleep(int(wait))
                continue
        except (urllib.error.URLError, OSError) as exc:
            message = "Slack unreachable ({})".format(type(exc).__name__)
        break
    raise SendError(message) from None


def _identity(record):
    """userIdentity can be missing or null."""
    return record.get("userIdentity") or {}


def sign_ins(records):
    """The console sign-ins worth a message, out of one log file."""
    return [r for r in records
            if r.get("eventName") == "ConsoleLogin"
            and _identity(r).get("type") in WATCHED_IDENTITIES]


def _when(record):
    """Slack shows the time in the reader's own time zone."""
    text = str(record.get("eventTime", "?"))
    try:
        moment = datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except ValueError:
        return escape(text)
    return "<!date^{}^{{date_num}} at {{time}}|{}>".format(int(moment.timestamp()), text)


def _render(record, title, outcome, ok, who=None, event=None):
    """Title, then where, who, when and how it ended. Every value from the log is escaped."""
    return "{} *{}*\n• Account: {}\n• Who: {}, from {}\n• When: {}\n• Outcome: {}{}".format(
        ":rotating_light:" if ok else ":warning:", escape(title), escape(_account_name(record)),
        escape(who or _actor(_identity(record))), escape(record.get("sourceIPAddress", "?")),
        _when(record), escape(outcome), " (`{}`)".format(escape(event)) if event else "")


def render_sign_in(record):
    identity = _identity(record)
    who = "root" if identity.get("type") == "Root" else identity.get("userName", "IAM user")
    ok = (record.get("responseElements") or {}).get("ConsoleLogin") == "Success"
    mfa = (record.get("additionalEventData") or {}).get("MFAUsed", "?")
    outcome = "succeeded" if ok else "failed"
    return _render(record, "AWS console sign-in " + outcome,
                   "{}, MFA {}".format(outcome, {"Yes": "used", "No": "not used"}.get(mfa, mfa)), ok, who)


def credential_changes(records):
    """Attempts to create long-lived IAM credentials, successful or not."""
    return [r for r in records
            if r.get("eventSource") == "iam.amazonaws.com"
            and r.get("eventName") in CREDENTIAL_TITLES]


def _account_name(record):
    identity = _identity(record)
    return ACCOUNT_NAMES.get(record.get("recipientAccountId") or identity.get("accountId"),
                             "unrecognized account")


def _actor(identity):
    kind = identity.get("type")
    if kind == "Root":
        return "root"
    if kind == "IAMUser":
        return identity.get("userName", "IAM user")
    # A program that gave no name to its session: the SDK makes one up.
    session = (identity.get("arn") or "").rsplit("/", 1)[-1]
    if re.fullmatch(r"(aws-go-sdk|botocore-session|aws-sdk-js(-session)?)-\d+", session):
        return "a program without a name ({})".format(session.rsplit("-", 1)[0])
    # SSO and other roles: the session name after the last slash, e.g. the SSO user.
    # Calls made on the SSO portal have no ARN, and those made by AWS name the service.
    return (identity.get("arn") or identity.get("userName")
            or identity.get("invokedBy") or identity.get("type") or "?").rsplit("/", 1)[-1]


def _outcome(record):
    error = record.get("errorCode")
    return "blocked ({})".format(error) if error else "succeeded"


def render_credential_change(record):
    params = record.get("requestParameters")
    if params is None:
        # A denied call is logged without its parameters: the target is not known.
        target = "user not recorded in the log"
    else:
        # CreateAccessKey without a user name acts on the caller itself.
        target = params.get("userName") or "itself"
    name = record.get("eventName")
    return _render(record, "{}: {}".format(CREDENTIAL_TITLES[name], target),
                   _outcome(record), not record.get("errorCode"), event=name)


def root_key_uses(records):
    """Root calls signed with a long-lived access key (AKIA...), one per account per
    log file. Console sessions use temporary keys (ASIA...) and are covered by the
    sign-in message instead: alerting on each of their calls would flood the channel."""
    seen = {}
    for r in records:
        identity = _identity(r)
        if identity.get("type") == "Root" and str(identity.get("accessKeyId", "")).startswith("AKIA"):
            seen.setdefault(_account_name(r), r)
    return list(seen.values())


def render_root_key_use(record):
    return _render(record, "Root access key in use",
                   "root should have no access key: delete it", True, event=record.get("eventName", "?"))


def _event_name(record):
    """Lambda logs its events with the API version: UpdateFunctionCode20150331v2."""
    name = record.get("eventName") or ""
    if record.get("eventSource") == "lambda.amazonaws.com":
        return re.sub(r"\d{8}(v\d+)?$", "", name)
    return name


def _touches_chain(record, fields, bucket):
    params = record.get("requestParameters") or {}
    names = []
    for field in fields:
        value = params.get(field)
        names += value if isinstance(value, list) else [value]
    source = record.get("eventSource")
    if source == "s3.amazonaws.com":
        return bucket in names
    if source == "ssm.amazonaws.com":
        return WEBHOOK_PARAMETER in names
    # By name or by ARN: in an ARN the name is one of the parts between colons.
    return any(part.startswith("org-alerts") for name in names for part in str(name).split(":"))


def guardrail_changes(records, bucket):
    """Calls that weaken a guardrail or this alert chain, successful or not."""
    found = []
    for r in records:
        source, name = r.get("eventSource"), _event_name(r)
        fields, chain_events = CHAIN_CHANGES.get(source, ((), {}))
        if name in WATCHED_CHANGES.get(source, ()) or (
                name in chain_events and _touches_chain(r, fields, bucket)):
            found.append(r)
    return found


def _outside_accounts(document):
    """True if a trust policy lets in an AWS account that is not in the organization."""
    policy = json.loads(document) if isinstance(document, str) else document
    statements = policy.get("Statement", [])
    for statement in statements if isinstance(statements, list) else [statements]:
        if statement.get("Effect") != "Allow":
            continue
        if "NotPrincipal" in statement:
            return True
        principal = statement.get("Principal") or {}
        trusted = principal if isinstance(principal, str) else principal.get("AWS", [])
        for entry in trusted if isinstance(trusted, list) else [trusted]:
            account = re.search(r"\d{12}", entry)
            if entry == "*" or (account and account.group() not in ACCOUNT_NAMES):
                return True
    return False


def outside_trusts(records):
    """Roles created or changed to trust an account outside the organization."""
    found = []
    for r in records:
        field = TRUST_EVENTS.get(r.get("eventName"))
        document = (r.get("requestParameters") or {}).get(field) if field else None
        if r.get("eventSource") != "iam.amazonaws.com" or not document:
            continue
        try:
            outside = _outside_accounts(document)
        except (ValueError, AttributeError, TypeError):
            outside = True  # not readable: better one message too many
        if outside:
            found.append(r)
    return found


def _render_call(record, title):
    return _render(record, title, _outcome(record), not record.get("errorCode"), event=_event_name(record))


def render_guardrail_change(record):
    source, name = record.get("eventSource"), _event_name(record)
    return _render_call(record, WATCHED_CHANGES.get(source, {}).get(name)
                        or CHAIN_CHANGES[source][1][name])


def render_outside_trust(record):
    return _render_call(record, "An outside account can enter through a role")


def _read_log(bucket, key):
    response = boto3.client("s3", region_name=TRAIL_REGION).get_object(Bucket=bucket, Key=key)
    return json.loads(gzip.decompress(response["Body"].read())).get("Records", [])


def _handle_trail_file(detail):
    bucket = detail["bucket"]["name"]
    records = [r for r in _read_log(bucket, detail["object"]["key"]) if isinstance(r, dict)]
    items = []
    for found, render in (
            (sign_ins(records), render_sign_in),
            (credential_changes(records), render_credential_change),
            (root_key_uses(records), render_root_key_use),
            (guardrail_changes(records, bucket), render_guardrail_change),
            (outside_trusts(records), render_outside_trust)):
        items += [render(r) for r in found]
    if not items:
        return
    # One message per file: if Slack refuses it, the retry repeats nothing already sent.
    # What succeeded (:rotating_light:) comes before what was blocked or failed.
    items.sort(key=lambda item: not item.startswith(":rotating_light:"))
    if len(items) > MAX_ITEMS:
        items[MAX_ITEMS:] = ["...and {} more events in the same log file".format(
            len(items) - MAX_ITEMS)]
    post("\n\n".join(items + [HINT]))


def _handle_sns(sns):
    try:
        message = json.loads(sns.get("Message", ""))
    except ValueError:
        message = None

    if isinstance(message, dict) and message.get("AlarmName"):
        text = message.get("AlarmDescription") or message["AlarmName"]
        post(":warning: *AWS alarm*: {}".format(escape(text)))
    else:
        # AWS Budgets writes plain text with the amounts in it: the subject says
        # which budget crossed which line, and the amounts stay in the console.
        post(":moneybag: {}".format(escape(sns.get("Subject") or "AWS notification without a subject")))


def handler(event, _context):
    if event.get("heartbeat"):
        post(HEARTBEAT)
        return
    if event.get("detail-type") == "Object Created":
        _handle_trail_file(event["detail"])
        return
    for record in event.get("Records", []):
        _handle_sns(record["Sns"])
