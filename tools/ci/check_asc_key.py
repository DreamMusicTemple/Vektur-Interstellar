#!/usr/bin/env python3
"""check_asc_key.py — test the App Store Connect API key before Xcode uses it.

Reads ASC_KEY_ID, ASC_ISSUER_ID, APPLE_TEAM_ID and KEY_PATH from the environment,
checks each value's shape, then makes one read-only call to the App Store Connect API
(list apps with this bundle ID). Prints which part is wrong in plain words.
Never prints a secret value. Uses only the standard library and the openssl CLI.
"""
import base64, json, os, re, subprocess, sys, time, urllib.error, urllib.request

BUNDLE_ID = "com.dreammusictemple.vekturinterstellar"
problems = []

def err(msg):
    print(f"::error::{msg}")
    problems.append(msg)

def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

key_id = os.environ.get("ASC_KEY_ID", "").strip()
issuer = os.environ.get("ASC_ISSUER_ID", "").strip()
team = os.environ.get("APPLE_TEAM_ID", "").strip()
key_path = os.environ.get("KEY_PATH", "")

UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
TEN = re.compile(r"^[A-Z0-9]{10}$")

# 1. Shapes
if not TEN.match(key_id):
    hint = " It looks like the Issuer ID." if UUID.match(key_id) else ""
    err(f"V_INTERSTELLAR_ASC_KEY_ID should be 10 capital letters/digits (e.g. ABC123DEFG); it is {len(key_id)} characters.{hint}")
else:
    print(f"Key ID: 10 characters — ok")
if not UUID.match(issuer):
    hint = " That looks like a Key ID or Team ID, not the Issuer ID." if TEN.match(issuer) else ""
    err(f"VEKTUR_INTERSTELLAR_ASC_ISSUER_ID should be a long ID like 69a6de7e-1234-47e3-e053-5b8c7c11a4d1 (36 characters); it is {len(issuer)} characters.{hint}")
else:
    print("Issuer ID: UUID format — ok")
if not TEN.match(team):
    err(f"VEKTUR_INTERSTELLAR_APPLE_TEAM_ID should be 10 capital letters/digits; it is {len(team)} characters.")
else:
    print("Team ID: 10 characters — ok")
if team and key_id and team == key_id:
    err("The Team ID and Key ID secrets hold the same value. The Team ID is on developer.apple.com › Account › Membership details.")

pem = open(key_path, "rb").read() if key_path and os.path.exists(key_path) else b""
if b"-----BEGIN PRIVATE KEY-----" not in pem or b"-----END PRIVATE KEY-----" not in pem:
    err("VEKTUR_INTERSTELLAR_ASC_PRIVATE_KEY must be the whole .p8 file text, from -----BEGIN PRIVATE KEY----- to -----END PRIVATE KEY----- (both lines included).")
else:
    p = subprocess.run(["openssl", "pkey", "-in", key_path, "-noout", "-text"], capture_output=True, text=True)
    if p.returncode != 0:
        err("The private key text could not be read (incomplete or changed while pasting). Paste the whole .p8 file again.")
    elif "prime256v1" not in p.stdout and "P-256" not in p.stdout:
        err("The private key is not an App Store Connect API key (.p8 from Users and Access › Integrations).")
    else:
        print("Private key: valid .p8 (EC P-256) — ok")

if problems:
    sys.exit(1)

# 2. Ask Apple (read-only)
now = int(time.time())
header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
payload = b64url(json.dumps({"iss": issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}).encode())
signing_input = f"{header}.{payload}".encode()
der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path], input=signing_input, capture_output=True, check=True).stdout

def der_to_raw(sig):  # ECDSA DER SEQUENCE(INTEGER r, INTEGER s) -> 64 bytes r||s
    i = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert sig[i] == 0x02
        n = sig[i + 1]; v = sig[i + 2:i + 2 + n]; i += 2 + n
        out += v.lstrip(b"\x00").rjust(32, b"\x00")
    return out

token = f"{header}.{payload}.{b64url(der_to_raw(der))}"
url = f"https://api.appstoreconnect.apple.com/v1/apps?filter[bundleId]={BUNDLE_ID}&fields[apps]=name,bundleId"
req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
try:
    with urllib.request.urlopen(req, timeout=30) as r:
        data = json.load(r)
    print("Apple accepted the API key — ok")
    apps = data.get("data", [])
    if apps:
        print(f"App record found: {apps[0]['attributes'].get('name')} ({BUNDLE_ID}) — ok")
    else:
        print(f"::warning::No App Store Connect app with bundle ID {BUNDLE_ID} is visible to this key yet. The upload will need it.")
except urllib.error.HTTPError as e:
    detail = ""
    try:
        detail = "; ".join(x.get("detail", "") for x in json.load(e).get("errors", []))
    except Exception:
        pass
    if e.code == 401:
        err("Apple rejected the key (401). The Key ID, Issuer ID and .p8 text do not belong together, or the key was revoked, "
            "or it is an Individual key. Use a Team key (Users and Access › Integrations › App Store Connect API › Team Keys): "
            "its Key ID from the table, the Issuer ID shown above the table, and that same key's .p8 file. " + detail)
    elif e.code == 403:
        err("Apple accepted the key but it lacks permission (403). Give it the Admin role, or make a new Team key with Access: Admin. " + detail)
    else:
        err(f"App Store Connect answered HTTP {e.code}. {detail}")
    sys.exit(1)
except urllib.error.URLError as e:
    print(f"::warning::Could not reach App Store Connect to test the key ({e.reason}); continuing.")
