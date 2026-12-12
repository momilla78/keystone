"""Run with: python3 -m unittest discover -s lambda/org_alerts

boto3 is stubbed: it ships with the Lambda runtime and is not needed to test what
gets sent, which is the part that can go wrong silently.
"""

import gzip
import json
import os
import sys
import types
import unittest

fake_boto3 = types.ModuleType("boto3")
fake_boto3.client = lambda *a, **k: None
sys.modules.setdefault("boto3", fake_boto3)
os.environ["ACCOUNT_NAMES"] = json.dumps({"111122223333": "management"})
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import handler as h  # noqa: E402

WEBHOOK = "https://hooks.slack.com/services/T/B/x"


def login(kind="Root", outcome="Success", **extra):
    record = {
        "eventName": "ConsoleLogin", "eventTime": "2026-01-15T10:00:00Z",
        "userIdentity": {"type": kind, "accountId": "111122223333", "userName": "breakglass"},
        "recipientAccountId": "111122223333", "sourceIPAddress": "203.0.113.9",
        "responseElements": {"ConsoleLogin": outcome},
        "additionalEventData": {"MFAUsed": "Yes"},
    }
    record.update(extra)
    return record


def trail_event(key="AWSLogs/o-exampleorgid/111122223333/CloudTrail/us-east-1/2026/01/15/a.json.gz"):
    return {"detail-type": "Object Created", "source": "aws.s3",
            "detail": {"bucket": {"name": "b"}, "object": {"key": key}}}


class Base(unittest.TestCase):
    def setUp(self):
        self.sent = []
        self.saved = h.post, h._read_log
        h.post = self.sent.append

    def tearDown(self):
        h.post, h._read_log = self.saved


class TestSignIns(Base):
    def feed(self, *records):
        h._read_log = lambda bucket, key: list(records)
        h.handler(trail_event(), None)

    def test_root_sign_in_is_sent_with_the_account_name_not_the_id(self):
        self.feed(login())
        self.assertEqual(len(self.sent), 1)
        self.assertIn("root", self.sent[0])
        self.assertIn("management", self.sent[0])
        self.assertNotIn("111122223333", self.sent[0])

    def test_iam_user_is_named(self):
        self.feed(login("IAMUser"))
        self.assertIn("breakglass", self.sent[0])

    def test_sso_sign_in_is_the_normal_way_in_and_stays_quiet(self):
        self.feed(login("AssumedRole"))
        self.assertEqual(self.sent, [])

    def test_other_events_stay_quiet(self):
        self.feed(dict(login(), eventName="GetCallerIdentity"))
        self.assertEqual(self.sent, [])

    def test_failed_attempt_says_so(self):
        self.feed(login(outcome="Failure"))
        self.assertIn("failed", self.sent[0])

    def test_unknown_account_is_flagged_not_hidden(self):
        record = login(recipientAccountId="444455556666")
        record["userIdentity"]["accountId"] = "444455556666"
        self.feed(record)
        self.assertIn("unrecognized account", self.sent[0])
        self.assertNotIn("444455556666", self.sent[0])

    def test_hostile_field_cannot_inject_a_mention(self):
        self.feed(login(sourceIPAddress="<!channel>"))
        self.assertNotIn("<!channel>", self.sent[0])


class TestOtherInputs(Base):
    def sns(self, message, subject=None):
        h.handler({"Records": [{"Sns": {"Message": message, "Subject": subject}}]}, None)

    def test_alarm_uses_its_description(self):
        self.sns(json.dumps({"AlarmName": "x", "AlarmDescription": "Cost Ledger stopped"}))
        self.assertIn("Cost Ledger stopped", self.sent[0])

    def test_budget_sends_the_subject_and_never_the_amounts(self):
        self.sns("Your budget is 18.52 USD", "AWS Budgets: org-total has exceeded")
        self.assertIn("org-total", self.sent[0])
        self.assertNotIn("18.52", self.sent[0])

    def test_heartbeat(self):
        h.handler({"heartbeat": True}, None)
        self.assertEqual(self.sent, [h.HEARTBEAT])


def iam_call(name, error=None, **identity):
    record = {
        "eventSource": "iam.amazonaws.com", "eventName": name,
        "eventTime": "2026-01-15T11:00:00Z", "recipientAccountId": "111122223333",
        "sourceIPAddress": "203.0.113.9",
        "userIdentity": identity or {
            "type": "AssumedRole", "accountId": "111122223333",
            "arn": "arn:aws:sts::111122223333:assumed-role/AWSReservedSSO_ProjectAdmin_x/platform-admin"},
        "requestParameters": {"userName": "backdoor"},
    }
    if error:
        record["errorCode"] = error
    return record


class TestCredentials(Base):
    def feed(self, *records):
        h._read_log = lambda bucket, key: list(records)
        h.handler(trail_event(), None)

    def test_access_key_creation_is_sent_with_who_and_for_whom(self):
        self.feed(iam_call("CreateAccessKey"))
        self.assertEqual(len(self.sent), 1)
        for part in ("CreateAccessKey", "backdoor", "management", "platform-admin", "succeeded"):
            self.assertIn(part, self.sent[0])
        self.assertNotIn("111122223333", self.sent[0])

    def test_attempt_blocked_by_the_scp_still_says_so(self):
        self.feed(iam_call("CreateUser", error="AccessDenied"))
        self.assertIn("blocked (AccessDenied)", self.sent[0])

    def test_denied_call_logged_without_parameters_does_not_claim_a_target(self):
        record = iam_call("CreateUser", error="AccessDenied")
        record["requestParameters"] = None
        self.feed(record)
        self.assertIn("user not recorded", self.sent[0])
        self.assertNotIn("itself", self.sent[0])

    def test_other_iam_calls_stay_quiet(self):
        self.feed(iam_call("CreateRole"), iam_call("ListUsers"))
        self.assertEqual(self.sent, [])

    def test_root_long_lived_key_is_sent_once_per_file(self):
        root = {"type": "Root", "accountId": "111122223333", "accessKeyId": "AKIAEXAMPLE"}
        calls = [dict(iam_call("ListUsers", **root), eventSource="iam.amazonaws.com")
                 for _ in range(3)]
        self.feed(*calls)
        self.assertEqual(len(self.sent), 1)
        self.assertIn("Root access key", self.sent[0])
        self.assertNotIn("AKIAEXAMPLE", self.sent[0])

    def test_root_console_session_calls_stay_quiet(self):
        root = {"type": "Root", "accountId": "111122223333", "accessKeyId": "ASIAEXAMPLE"}
        self.feed(iam_call("ListUsers", **root))
        self.assertEqual(self.sent, [])

    def test_hostile_user_name_cannot_inject_a_mention(self):
        record = iam_call("CreateUser")
        record["requestParameters"]["userName"] = "<!channel>"
        self.feed(record)
        self.assertNotIn("<!channel>", self.sent[0])


class TestPost(unittest.TestCase):
    def setUp(self):
        self.saved = h._webhook, h.urllib.request.urlopen

    def tearDown(self):
        h._webhook, h.urllib.request.urlopen = self.saved

    def test_refuses_a_stored_value_that_is_not_slack(self):
        h._webhook = "https://evil.example/services/x"
        with self.assertRaises(h.SendError):
            h.post("hello")

    def test_error_never_contains_the_webhook(self):
        h._webhook = WEBHOOK

        def boom(request, timeout):
            raise h.urllib.error.URLError("no route to " + request.full_url)
        h.urllib.request.urlopen = boom
        with self.assertRaises(h.SendError) as ctx:
            h.post("hello")
        self.assertNotIn("hooks.slack.com", str(ctx.exception))
        self.assertTrue(ctx.exception.__suppress_context__)


class TestRealFormat(unittest.TestCase):
    def test_gzip_body_is_parsed(self):
        body = gzip.compress(json.dumps({"Records": [login()]}).encode())
        self.assertEqual(h.sign_ins(json.loads(gzip.decompress(body))["Records"])[0]
                         ["eventName"], "ConsoleLogin")


if __name__ == "__main__":
    unittest.main()
