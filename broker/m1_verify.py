#!/usr/bin/env python3
"""M1 broker evidence tool. Runs ON the broker host (via SSM Run Command, as root).

  publish [N] [TEXT]   publish N guaranteed events to demo/message/submitted/v1 via Solace
                       REST messaging (pg-tester, persistent, DMQ-eligible). Prints eventIds.
  list                 per-queue spooled messages: msgId, spooled time, dmqEligible, redeliveries
  config               configured queues / client usernames / VPN auth (no secrets)
  purge QUEUE|all      delete spooled messages from a queue (test cleanup)
  publish-special      M2 encoding test: one event whose text has Unicode, & + = % quotes, newlines
  rdp                  M2: RDP / REST consumer state and delivery counters (SEMP monitor)
  probe-ingress HOST PATH   M2: call the ingress API from the broker IP without a key and with a
                       wrong key (both must be 403; nothing may reach SQS)

Assumptions this tool exists to PROVE (Solace docs could not be fetched at M1 time):
  - REST messaging listens on container port 9000, POST /TOPIC/<topic> publishes.
  - Header Solace-Delivery-Mode: persistent -> HTTP 200 only after the message is spooled.
  - Header Solace-DMQ-Eligible: true marks the message DMQ-eligible (visible in `list`).
"""
import base64
import datetime
import json
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

REGION, PREFIX, VPN = "us-east-2", "solace-playground", "default"
TOPIC = "demo/message/submitted/v1"
QUEUES = ["demo.processing.v1", "demo.audit.v1", "demo.dmq.v1"]

with open("/etc/solace/admin_password") as f:
    ADMIN = "Basic " + base64.b64encode(("admin:" + f.read().strip()).encode()).decode()


def http(method, url, auth, body=None, headers=None):
    h = {"Authorization": auth, **(headers or {})}
    req = urllib.request.Request(url, data=body, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def semp(method, path, api="monitor", body=None):
    code, raw = http(method, f"http://127.0.0.1:8080/SEMP/v2/{api}{path}", ADMIN,
                     json.dumps(body).encode() if body is not None else None,
                     {"Content-Type": "application/json"})
    return code, (json.loads(raw) if raw else {})


def container_ip():
    return subprocess.check_output(["docker", "exec", "solace", "hostname", "-i"], text=True).split()[0]


def tester_auth():
    pw = subprocess.check_output(
        ["aws", "secretsmanager", "get-secret-value", "--region", REGION, "--secret-id",
         f"{PREFIX}/broker/client/tester", "--query", "SecretString", "--output", "text"], text=True).strip()
    return "Basic " + base64.b64encode(("pg-tester:" + pw).encode()).decode()


def publish(n=1, text="M1 guaranteed test event"):
    url = f"http://{container_ip()}:9000/TOPIC/{TOPIC}"
    auth = tester_auth()
    for i in range(n):
        eid = str(uuid.uuid4())
        evt = {"eventId": eid, "eventType": "demo.message.submitted", "schemaVersion": 1,
               "correlationId": eid,
               "occurredAt": datetime.datetime.utcnow().replace(microsecond=0).isoformat() + "Z",
               "data": {"text": f"{text} #{i + 1}"}}
        code, raw = http("POST", url, auth, json.dumps(evt, ensure_ascii=False).encode("utf-8"), {
            "Content-Type": "application/json; charset=utf-8",
            "Solace-Delivery-Mode": "persistent",
            "Solace-DMQ-Eligible": "true",
        })
        print(f"publish eventId={eid} -> HTTP {code} {raw.decode(errors='replace')[:200]}")


def guaranteed_active():
    # SEMP answering (401/200) does NOT mean the spool is loaded. Observed in M1: right after
    # a container restart SEMP was up but queue msg lists were empty until guaranteed messaging
    # finished activating. Port 5550 is not published, so query it inside the container.
    out = subprocess.run(["docker", "exec", "solace", "curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
                          "http://127.0.0.1:5550/health-check/guaranteed-active"], capture_output=True, text=True)
    return out.stdout.strip() == "200"


def list_msgs():
    if not guaranteed_active():
        print("WARNING: guaranteed messaging not active yet; message lists may be incomplete")
    for q in QUEUES:
        code, d = semp("GET", f"/msgVpns/{VPN}/queues/{urllib.parse.quote(q, safe='')}/msgs?count=100")
        msgs = d.get("data", []) if code == 200 else []
        print(f"{q}: {len(msgs)} message(s)" + ("" if code == 200 else f"  (HTTP {code} {d.get('meta', {}).get('error')})"))
        for m in msgs:
            ts = datetime.datetime.utcfromtimestamp(m.get("spooledTime", 0)).isoformat() + "Z"
            print(f"   msgId={m.get('msgId')} spooled={ts} dmqEligible={m.get('dmqEligible')} "
                  f"redelivered={m.get('redeliveryCount')} size={m.get('contentSize')}")


def config():
    _, v = semp("GET", f"/msgVpns/{VPN}?select=msgVpnName,authenticationBasicType,maxMsgSpoolUsage", api="config")
    print("vpn:", v.get("data"))
    _, qs = semp("GET", f"/msgVpns/{VPN}/queues?select=queueName,maxMsgSpoolUsage,maxRedeliveryCount,deadMsgQueue,"
                        "respectTtlEnabled,maxTtl,rejectMsgToSenderOnDiscardBehavior&count=50", api="config")
    for q in qs.get("data", []):
        print("queue:", q)
    _, us = semp("GET", f"/msgVpns/{VPN}/clientUsernames?select=clientUsername,enabled,aclProfileName,"
                        "clientProfileName&count=50", api="config")
    for u in us.get("data", []):
        print("client:", u)


def purge(target):
    for q in (QUEUES if target == "all" else [target]):
        qe = urllib.parse.quote(q, safe="")
        _, d = semp("GET", f"/msgVpns/{VPN}/queues/{qe}/msgs?count=100&select=msgId")
        ids = [m["msgId"] for m in d.get("data", [])]
        for mid in ids:
            semp("PUT", f"/msgVpns/{VPN}/queues/{qe}/msgs/{mid}/delete", api="action", body={})
        print(f"{q}: deleted {len(ids)} message(s)")


SPECIAL_TEXT = "Ünïcödé ✓ 日本語 🚀 | a & b + c = 100% | \"quoted\" 'single' <tag> \\ back | line1\nline2\r\nline3"


def rdp():
    _, d = semp("GET", f"/msgVpns/{VPN}/restDeliveryPoints/pg-ingress")
    r = d.get("data", {})
    print("rdp:", {k: r.get(k) for k in ("restDeliveryPointName", "enabled", "up", "lastFailureReason", "lastFailureTime")})
    _, d = semp("GET", f"/msgVpns/{VPN}/restDeliveryPoints/pg-ingress/restConsumers/apigw")
    c = d.get("data", {})
    keys = [k for k in sorted(c) if any(s in k.lower() for s in
            ("up", "enabled", "remote", "fail", "status", "http", "msg", "request", "response", "connection"))]
    for k in keys:
        if "password" not in k.lower() and "headervalue" not in k.lower():
            print(f"   {k} = {c[k]}")
    _, d = semp("GET", f"/msgVpns/{VPN}/restDeliveryPoints/pg-ingress/queueBindings")
    for b in d.get("data", []):
        print("binding:", {k: b.get(k) for k in ("queueBindingName", "postRequestTarget", "up", "lastFailureReason")})


def probe_ingress(host, path):
    url = f"https://{host}{path}"
    body = json.dumps({"probe": True}).encode()
    for label, key in (("no key", None), ("wrong key", "x" * 40)):
        h = {"Content-Type": "application/json"}
        if key:
            h["x-api-key"] = key
        req = urllib.request.Request(url, data=body, method="POST", headers=h)
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                code, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            code, raw = e.code, e.read()
        print(f"probe {label:9} -> HTTP {code} {raw.decode(errors='replace')[:120]}")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "list"
    if cmd == "publish-special":
        publish(1, SPECIAL_TEXT)
        print("expected text (repr):", repr(SPECIAL_TEXT + " #1"))
        sys.exit(0)
    if cmd == "rdp":
        rdp()
        sys.exit(0)
    if cmd == "probe-ingress":
        probe_ingress(sys.argv[2], sys.argv[3])
        sys.exit(0)
    if cmd == "publish":
        publish(int(sys.argv[2]) if len(sys.argv) > 2 else 1, *(sys.argv[3:4]))
    elif cmd == "list":
        list_msgs()
    elif cmd == "config":
        config()
    elif cmd == "purge":
        purge(sys.argv[2] if len(sys.argv) > 2 else "all")
    else:
        sys.exit(__doc__)
