#!/usr/bin/env python3
"""Keep CI from filling the Apple account's certificate slots.

Every fresh CI runner has an empty keychain, so automatic signing with the API key creates a
new Apple Development certificate on each run until the account hits its limit. This script:

  snapshot <file>   save the ids of the development certificates that exist before the build
  cleanup  <file>   revoke development certificates that appeared since the snapshot
                    (made by this run's xcodebuild)

Revoking a development certificate never affects builds already on TestFlight or the App
Store: those are signed with a distribution certificate, which this script never touches.

Needs ASC_KEY_ID, ASC_ISSUER_ID and ~/private_keys/AuthKey_<id>.p8. Python stdlib + openssl.
"""
import base64, json, os, subprocess, sys, time, urllib.request, urllib.error

API = "https://api.appstoreconnect.apple.com/v1"
DEV_TYPES = {"DEVELOPMENT", "IOS_DEVELOPMENT", "APPLE_DEVELOPMENT", "MAC_APP_DEVELOPMENT"}
API_NAME = "Created via API"


def b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def der_to_raw(sig: bytes) -> bytes:
    # ECDSA DER: 30 len 02 lenR R 02 lenS S -> fixed 32-byte R || S
    i = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert sig[i] == 0x02
        n = sig[i + 1]
        v = sig[i + 2:i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def token() -> str:
    kid, iss = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"]
    key = os.path.expanduser(f"~/private_keys/AuthKey_{kid}.p8")
    head = b64url(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
    now = int(time.time())
    body = b64url(json.dumps({"iss": iss, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}).encode())
    signing_input = f"{head}.{body}".encode()
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key], input=signing_input,
                         capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64url(der_to_raw(der))}"


def call(method: str, path: str):
    req = urllib.request.Request(API + path, method=method, headers={"Authorization": f"Bearer {token()}"})
    with urllib.request.urlopen(req, timeout=30) as r:
        data = r.read()
        return json.loads(data) if data else None


def dev_certs():
    certs, path = [], "/certificates?limit=200&fields[certificates]=name,certificateType,serialNumber,expirationDate"
    while path:
        page = call("GET", path)
        certs += [c for c in page["data"] if c["attributes"]["certificateType"] in DEV_TYPES
                  or ("DEVELOPMENT" in c["attributes"]["certificateType"] and "DISTRIBUTION" not in c["attributes"]["certificateType"])]
        nxt = page.get("links", {}).get("next")
        path = nxt[len(API):] if nxt else None
    return certs


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("snapshot", "cleanup"):
        sys.exit(__doc__)
    mode, file = sys.argv[1], sys.argv[2]
    certs = dev_certs()
    if mode == "snapshot":
        with open(file, "w") as f:
            json.dump([c["id"] for c in certs], f)
        print(f"{len(certs)} development certificates before the build")
        return
    try:
        before = set(json.load(open(file)))
    except FileNotFoundError:
        print("no snapshot; nothing revoked")
        return
    # Any development certificate that appeared during this run was made by this run's xcodebuild
    # (the API reports names like "Apple Development: Created via API (...)", not the portal's label).
    new = [c for c in certs if c["id"] not in before]
    for c in certs:
        a = c["attributes"]
        print(f"seen {a['certificateType']} '{a['name']}' {'NEW' if c in new else 'old'}")
    for c in new:
        try:
            call("DELETE", f"/certificates/{c['id']}")
            print(f"revoked this run's development certificate {c['attributes']['serialNumber']}")
        except urllib.error.HTTPError as e:
            print(f"could not revoke {c['id']}: {e.code}")
    if not new:
        print("this run created no development certificate")


if __name__ == "__main__":
    main()
