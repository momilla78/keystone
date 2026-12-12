"""Sends to Slack what must be known even when no workstation is on.

Three inputs:
  - an org trail log file landed in S3, through EventBridge: look for console
    sign-ins by root or by an IAM user (SSO sign-ins are a different identity type
    and stay out, since they are the normal way in), for any attempt to create
    long-lived IAM credentials (a user, an access key, a console password), and
    for root using a long-lived access key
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
import urllib.error
import urllib.request

import boto3

WEBHOOK_PARAMETER = os.environ.get("WEBHOOK_PARAMETER", "/org-alerts/slack-webhook")
WEBHOOK_PREFIX = "https://hooks.slack.com/services/"
TRAIL_REGION = os.environ.get("TRAIL_REGION", "us-east-1")
ACCOUNT_NAMES = json.loads(os.environ.get("ACCOUNT_NAMES", "{}"))
WATCHED_IDENTITIES = ("Root", "IAMUser")
HEARTBEAT = ("AWS alerts are active: this channel receives root and IAM sign-ins, IAM "
             "credentials created, budgets and alarms.")
UNKNOWN_ACCOUNT = "unrecognized account"
# Long-lived credentials: an SCP denies them in member accounts, so in those an event
# here is an attempt that was blocked; in management it would succeed.
CREDENTIAL_EVENTS = ("CreateUser", "CreateAccessKey", "CreateLoginProfile", "UpdateLoginProfile")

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
    return str(text).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def post(text):
    webhook = _get_webhook()
    if not webhook.startswith(WEBHOOK_PREFIX):
        raise SendError("the stored webhook is not a Slack webhook")
    body = json.dumps({"text": text, "unfurl_links": False,
                       "unfurl_media": False}).encode("utf-8")
    request = urllib.request.Request(
        webhook, data=body, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=15):
            return
    except urllib.error.HTTPError as exc:
        message = "Slack answered HTTP {}".format(exc.code)
    except (urllib.error.URLError, OSError) as exc:
        message = "Slack unreachable ({})".format(type(exc).__name__)
    raise SendError(message) from None


def sign_ins(records):
    """The console sign-ins worth a message, out of one log file."""
    return [r for r in records
            if r.get("eventName") == "ConsoleLogin"
            and r.get("userIdentity", {}).get("type") in WATCHED_IDENTITIES]


def render_sign_in(record):
    identity = record.get("userIdentity", {})
    who = "root" if identity.get("type") == "Root" else identity.get("userName", "IAM user")
    outcome = (record.get("responseElements") or {}).get("ConsoleLogin", "?")
    mfa = (record.get("additionalEventData") or {}).get("MFAUsed", "?")
    icon = ":rotating_light:" if outcome == "Success" else ":warning:"
    return "{} *Console sign-in {}*: {} on {}, from {}, MFA {}, {}".format(
        icon,
        "succeeded" if outcome == "Success" else "failed",
        escape(who), escape(_account_name(record)), escape(record.get("sourceIPAddress", "?")),
        escape(mfa), escape(record.get("eventTime", "?")))


def credential_changes(records):
    """Attempts to create long-lived IAM credentials, successful or not."""
    return [r for r in records
            if r.get("eventSource") == "iam.amazonaws.com"
            and r.get("eventName") in CREDENTIAL_EVENTS]


def _account_name(record):
    identity = record.get("userIdentity", {})
    return ACCOUNT_NAMES.get(record.get("recipientAccountId") or identity.get("accountId"),
                             UNKNOWN_ACCOUNT)


def _actor(identity):
    kind = identity.get("type")
    if kind == "Root":
        return "root"
    if kind == "IAMUser":
        return identity.get("userName", "IAM user")
    # SSO and other roles: the session name after the last slash, e.g. the SSO user.
    return identity.get("arn", "?").rsplit("/", 1)[-1]


def render_credential_change(record):
    params = record.get("requestParameters")
    if params is None:
        # A denied call is logged without its parameters: the target is not known.
        target = "user not recorded in the log"
    else:
        # CreateAccessKey without a user name acts on the caller itself.
        target = params.get("userName") or "itself"
    error = record.get("errorCode")
    outcome = "blocked ({})".format(error) if error else "succeeded"
    icon = ":warning:" if error else ":rotating_light:"
    return "{} *Long-lived IAM credential*: {} for {} on {}, by {}, {}, {}".format(
        icon, escape(record.get("eventName", "?")), escape(target),
        escape(_account_name(record)), escape(_actor(record.get("userIdentity", {}))),
        outcome, escape(record.get("eventTime", "?")))


def root_key_uses(records):
    """Root calls signed with a long-lived access key (AKIA...), one per account per
    log file. Console sessions use temporary keys (ASIA...) and are covered by the
    sign-in message instead: alerting on each of their calls would flood the channel."""
    seen = {}
    for r in records:
        identity = r.get("userIdentity", {})
        if identity.get("type") == "Root" and str(identity.get("accessKeyId", "")).startswith("AKIA"):
            seen.setdefault(_account_name(r), r)
    return list(seen.values())


def render_root_key_use(record):
    return (":rotating_light: *Root access key in use* on {}: {} from {}, {}. "
            "Root should have no access key: delete it".format(
                escape(_account_name(record)), escape(record.get("eventName", "?")),
                escape(record.get("sourceIPAddress", "?")), escape(record.get("eventTime", "?"))))


def _read_log(bucket, key):
    response = boto3.client("s3", region_name=TRAIL_REGION).get_object(Bucket=bucket, Key=key)
    return json.loads(gzip.decompress(response["Body"].read())).get("Records", [])


def _handle_trail_file(detail):
    records = _read_log(detail["bucket"]["name"], detail["object"]["key"])
    for sign_in in sign_ins(records):
        post(render_sign_in(sign_in))
    for change in credential_changes(records):
        post(render_credential_change(change))
    for use in root_key_uses(records):
        post(render_root_key_use(use))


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
