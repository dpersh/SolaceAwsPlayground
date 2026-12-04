#!/usr/bin/env python3
"""Idempotent SEMP v2 configuration of Solace VPN "default" for the playground (M1).

Runs ON the broker host (via SSM Run Command, as root). Python 3.9 stdlib only.
- Validates every attribute and enum value against the broker's own SEMP spec
  (/SEMP/v2/config/spec) before changing anything.
- Creates objects that are missing and PATCHes existing ones, so it is safe to re-run.
- Client passwords come from Secrets Manager on the instance; they are never printed.

Usage:  python3 configure_vpn.py [--dry-run]
          [--rdp-host HOST --rdp-path PATH]   # M2: also configure the RDP to the ingress API
          [--rdp-enabled true|false]          # M2 tests: pause/resume RDP delivery
Env:    AWS_REGION (default us-east-2), PREFIX (default solace-playground)
"""
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

REGION = os.environ.get("AWS_REGION", "us-east-2")
PREFIX = os.environ.get("PREFIX", "solace-playground")
VPN = "default"
SEMP = "http://127.0.0.1:8080/SEMP/v2/config"
DRY_RUN = "--dry-run" in sys.argv


def arg(name, default=None):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default


RDP_HOST, RDP_PATH = arg("--rdp-host"), arg("--rdp-path")
RDP_ENABLED = arg("--rdp-enabled", "true").lower() == "true"
RDP = "pg-ingress"

TOPIC = "demo/message/submitted/v1"
Q_PROC, Q_AUDIT, Q_DMQ = "demo.processing.v1", "demo.audit.v1", "demo.dmq.v1"


def enc(s):
    return urllib.parse.quote(s, safe="")


def enc_key(key):
    # SEMP composite keys (e.g. topic exceptions "smf,<topic>"): encode each part,
    # keep the separating comma literal. Single keys are encoded whole.
    return ",".join(enc(p) for p in key.split(",", 1)) if key.startswith(("smf,", "mqtt,")) else enc(key)


with open("/etc/solace/admin_password") as f:
    AUTH = "Basic " + base64.b64encode(("admin:" + f.read().strip()).encode()).decode()


def secret(name):
    return subprocess.check_output(
        ["aws", "secretsmanager", "get-secret-value", "--region", REGION,
         "--secret-id", f"{PREFIX}/broker/client/{name}", "--query", "SecretString", "--output", "text"],
        text=True).strip()


def semp(method, path, body=None, base=SEMP):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Authorization": AUTH, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, {"raw": raw.decode(errors="replace")[:300]}


# --- desired state -----------------------------------------------------------
# (definition, collection path, object key, payload, mode)
#   mode "upsert": POST if missing else PATCH;  "ensure": POST if missing;  "patch": PATCH only
V = f"/msgVpns/{VPN}"


def desired():
    pub_pw, test_pw = secret("publisher"), secret("tester")
    objs = [
        ("MsgVpn", None, V, {"authenticationBasicType": "internal"}, "patch"),
        ("MsgVpnClientProfile", f"{V}/clientProfiles", "pg-guaranteed", {
            "clientProfileName": "pg-guaranteed",
            "allowGuaranteedMsgSendEnabled": True,
            "allowGuaranteedMsgReceiveEnabled": True,
            "allowGuaranteedEndpointCreateEnabled": False,
            "allowTransactedSessionsEnabled": False,
        }, "upsert"),
        ("MsgVpnAclProfile", f"{V}/aclProfiles", "pg-publisher", {
            "aclProfileName": "pg-publisher",
            "clientConnectDefaultAction": "allow",
            "publishTopicDefaultAction": "disallow",
            "subscribeTopicDefaultAction": "disallow",
        }, "upsert"),
        ("MsgVpnAclProfilePublishTopicException", f"{V}/aclProfiles/pg-publisher/publishTopicExceptions",
         f"smf,{TOPIC}", {"publishTopicException": TOPIC, "publishTopicExceptionSyntax": "smf"}, "ensure"),
        ("MsgVpnAclProfile", f"{V}/aclProfiles", "pg-tester", {
            "aclProfileName": "pg-tester",
            "clientConnectDefaultAction": "allow",
            "publishTopicDefaultAction": "disallow",
            "subscribeTopicDefaultAction": "disallow",
        }, "upsert"),
        ("MsgVpnAclProfilePublishTopicException", f"{V}/aclProfiles/pg-tester/publishTopicExceptions",
         "smf,demo/>", {"publishTopicException": "demo/>", "publishTopicExceptionSyntax": "smf"}, "ensure"),
        ("MsgVpnAclProfileSubscribeTopicException", f"{V}/aclProfiles/pg-tester/subscribeTopicExceptions",
         "smf,demo/>", {"subscribeTopicException": "demo/>", "subscribeTopicExceptionSyntax": "smf"}, "ensure"),
        ("MsgVpnClientUsername", f"{V}/clientUsernames", "pg-publisher", {
            "clientUsername": "pg-publisher", "password": pub_pw, "aclProfileName": "pg-publisher",
            "clientProfileName": "pg-guaranteed", "enabled": True,
        }, "upsert"),
        ("MsgVpnClientUsername", f"{V}/clientUsernames", "pg-tester", {
            "clientUsername": "pg-tester", "password": test_pw, "aclProfileName": "pg-tester",
            "clientProfileName": "pg-guaranteed", "enabled": True,
        }, "upsert"),
        ("MsgVpnClientUsername", None, f"{V}/clientUsernames/default", {"enabled": False}, "patch"),
        # Dead message queue: receives DMQ-eligible messages that exceed redelivery/TTL.
        ("MsgVpnQueue", f"{V}/queues", Q_DMQ, {
            "queueName": Q_DMQ, "accessType": "exclusive", "owner": "pg-tester", "permission": "no-access",
            "maxMsgSpoolUsage": 100, "ingressEnabled": True, "egressEnabled": True,
        }, "upsert"),
        # Processing queue: protected path. Full/disabled -> NACK the publisher (no silent drop).
        # Owner is the RDP's internal client "#rdp/<name>": with owner pg-tester + no-access the
        # queue binding stayed down with "Permission Not Allowed" (observed M2). Only the bridge consumes.
        ("MsgVpnQueue", f"{V}/queues", Q_PROC, {
            "queueName": Q_PROC, "accessType": "exclusive", "owner": f"#rdp/{RDP}", "permission": "no-access",
            # D-014: redelivery delay MUST stay off for an RDP-bound queue. Observed on 10.26:
            # with redeliveryDelayEnabled=true the queue binding stays down with
            # "Redelivery delay support required" (no delivery at all). 11 attempts in ~10 s, then DMQ.
            "maxMsgSpoolUsage": 500, "maxRedeliveryCount": 10, "deadMsgQueue": Q_DMQ,
            "redeliveryDelayEnabled": False,
            "respectTtlEnabled": False, "rejectMsgToSenderOnDiscardBehavior": "always",
            "ingressEnabled": True, "egressEnabled": True,
        }, "upsert"),
        # Audit queue: best-effort, bounded, 7-day TTL; never NACKs the publisher
        # (otherwise a full audit queue would block or duplicate the processing flow).
        ("MsgVpnQueue", f"{V}/queues", Q_AUDIT, {
            "queueName": Q_AUDIT, "accessType": "exclusive", "owner": "pg-tester", "permission": "no-access",
            "maxMsgSpoolUsage": 200, "respectTtlEnabled": True, "maxTtl": 604800,
            "rejectMsgToSenderOnDiscardBehavior": "never",
            "ingressEnabled": True, "egressEnabled": True,
        }, "upsert"),
    ]
    for q in (Q_PROC, Q_AUDIT):
        objs.append(("MsgVpnQueueSubscription", f"{V}/queues/{enc(q)}/subscriptions", TOPIC,
                     {"subscriptionTopic": TOPIC}, "ensure"))

    # --- M2: REST Delivery Point -> ingress REST API (only the processing queue is bound) ----
    if RDP_HOST:
        if not RDP_PATH:
            sys.exit("ERROR: --rdp-path is required with --rdp-host")
        api_key = subprocess.check_output(
            ["aws", "secretsmanager", "get-secret-value", "--region", REGION, "--secret-id",
             f"{PREFIX}/ingress/api-key", "--query", "SecretString", "--output", "text"], text=True).strip()
        R = f"{V}/restDeliveryPoints"
        objs += [
            ("MsgVpnRestDeliveryPoint", R, RDP, {
                "restDeliveryPointName": RDP, "clientProfileName": "pg-guaranteed", "enabled": RDP_ENABLED,
            }, "upsert"),
            ("MsgVpnRestDeliveryPointRestConsumer", f"{R}/{RDP}/restConsumers", "apigw", {
                "restConsumerName": "apigw",
                "remoteHost": RDP_HOST, "remotePort": 443, "tlsEnabled": True,
                "authenticationScheme": "http-header",
                "authenticationHttpHeaderName": "x-api-key",
                "authenticationHttpHeaderValue": api_key,
                "httpMethod": "post",
                "outgoingConnectionCount": 3,
                "maxPostWaitTime": 30,
                "retryDelay": 3,
                "enabled": True,
            }, "upsert"),
            ("MsgVpnRestDeliveryPointQueueBinding", f"{R}/{RDP}/queueBindings", Q_PROC, {
                "queueBindingName": Q_PROC, "postRequestTarget": RDP_PATH,
            }, "upsert"),
        ]
    return objs


# --- spec validation ---------------------------------------------------------
def validate(objs):
    code, spec = semp("GET", "/spec")
    if code != 200 or "definitions" not in spec:
        sys.exit(f"ERROR: cannot read SEMP spec (HTTP {code}); refusing to configure blind.")
    defs, problems = spec["definitions"], []
    for d, _, _, payload, _ in objs:
        props = defs.get(d, {}).get("properties")
        if props is None:
            problems.append(f"{d}: definition not in spec")
            continue
        for k, v in payload.items():
            if k not in props:
                problems.append(f"{d}.{k}: unknown attribute")
            elif "enum" in props[k] and v not in props[k]["enum"]:
                problems.append(f"{d}.{k}={v!r}: not in {props[k]['enum']}")
    print(f"spec check: SEMP {spec.get('info', {}).get('version', '?')}, "
          f"{sum(len(o[3]) for o in objs)} attributes, {len(problems)} problem(s)")
    if problems:
        sys.exit("ERROR:\n  " + "\n  ".join(problems))


# --- apply -------------------------------------------------------------------
def redact(p):
    return {k: ("***" if k in ("password", "authenticationHttpHeaderValue") else v) for k, v in p.items()}


def apply(objs):
    failed = 0
    for d, coll, key, payload, mode in objs:
        path = key if mode == "patch" else f"{coll}/{enc_key(key)}"
        exists = semp("GET", path)[0] == 200
        if mode == "patch" or (mode == "upsert" and exists):
            action, method, target = "update", "PATCH", path
        elif not exists:
            action, method, target = "create", "POST", coll
        else:
            print(f"  ok      {d:40} {key}")
            continue
        if DRY_RUN:
            print(f"  {action:7} {d:40} {key}  {redact(payload)}")
            continue
        code, resp = semp(method, target, payload)
        if code == 200:
            print(f"  {action}d {d:40} {key}" if action == "create" else f"  updated {d:40} {key}")
        else:
            failed += 1
            err = resp.get("meta", {}).get("error", resp)
            print(f"  FAILED  {d:40} {key}  HTTP {code}: {err}")
    return failed


if __name__ == "__main__":
    objs = desired()
    validate(objs)
    failed = apply(objs)
    print("DRY RUN, nothing changed" if DRY_RUN else ("done" if not failed else f"{failed} FAILED"))
    sys.exit(1 if failed else 0)
