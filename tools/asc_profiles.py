#!/usr/bin/env python3
"""Install the App Store provisioning profiles for CFBTEL VPN, creating or renewing them when needed.

Uses the App Store Connect API (ASC_KEY_ID, ASC_ISSUER_ID and the .p8 key at ASC_KEY_PATH). For each profile name it
looks for an active App Store profile that includes the distribution certificate with serial DIST_CERT_SERIAL. If
there is none, it deletes a stale profile of the same name (expired, or made for an older certificate) and creates a
new one. Profiles are written to ~/Library/MobileDevice/Provisioning Profiles.

Needs PyJWT with cryptography (pip install "pyjwt[crypto]").
"""
import base64
import json
import os
import pathlib
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com/v1"
PROFILES = {
    "CFBTEL VPN App Store": "com.cfbtel.vpn",
    "CFBTEL VPN Tunnel App Store": "com.cfbtel.vpn.tunnel",
}


def token() -> str:
    key = pathlib.Path(os.environ["ASC_KEY_PATH"]).read_text()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
        key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


TOKEN = token()


def call(method: str, path: str, body=None):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")[:800]
        sys.exit(f"App Store Connect API {method} {path} failed: HTTP {e.code}\n{detail}")


def q(**params) -> str:
    return "?" + urllib.parse.urlencode(params)


def norm(serial: str) -> str:
    return serial.strip().upper().lstrip("0")


def main() -> None:
    serial = norm(os.environ["DIST_CERT_SERIAL"])
    certs = call("GET", "/certificates" + q(**{"filter[certificateType]": "DISTRIBUTION,IOS_DISTRIBUTION", "limit": 200}))["data"]
    cert = next((c for c in certs if norm(c["attributes"]["serialNumber"]) == serial), None)
    if not cert:
        sys.exit(f"The distribution certificate in IOS_DIST_P12 (serial {serial}) isn't in the Apple Developer "
                 "account. Create the Apple Distribution certificate from its CSR first (see README).")
    print(f"Distribution certificate: {cert['attributes']['name']} (expires {cert['attributes']['expirationDate'][:10]})")

    out = pathlib.Path.home() / "Library/MobileDevice/Provisioning Profiles"
    out.mkdir(parents=True, exist_ok=True)

    for name, bundle in PROFILES.items():
        found = call("GET", "/profiles" + q(**{"filter[name]": name, "include": "certificates", "limit": 20}))
        profile = None
        for p in found.get("data", []):
            if p["attributes"]["name"] != name:
                continue
            certs_of = [r["id"] for r in p["relationships"]["certificates"]["data"]] if "relationships" in p else []
            if p["attributes"]["profileState"] == "ACTIVE" and p["attributes"]["profileType"] == "IOS_APP_STORE" \
                    and cert["id"] in certs_of:
                profile = p
                break
            print(f"Removing out-of-date profile \"{name}\" ({p['attributes']['profileState']})")
            call("DELETE", f"/profiles/{p['id']}")
        if profile is None:
            ids = call("GET", "/bundleIds" + q(**{"filter[identifier]": bundle, "limit": 20}))["data"]
            bid = next((b for b in ids if b["attributes"]["identifier"] == bundle), None)
            if not bid:
                sys.exit(f"App ID {bundle} isn't registered in the Apple Developer account.")
            print(f"Creating profile \"{name}\" for {bundle}")
            profile = call("POST", "/profiles", {"data": {
                "type": "profiles",
                "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
                "relationships": {
                    "bundleId": {"data": {"type": "bundleIds", "id": bid["id"]}},
                    "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]},
                },
            }})["data"]
        attrs = profile["attributes"]
        path = out / f"{attrs['uuid']}.mobileprovision"
        path.write_bytes(base64.b64decode(attrs["profileContent"]))
        print(f"Installed \"{name}\" ({attrs['uuid']}, expires {attrs['expirationDate'][:10]})")


if __name__ == "__main__":
    main()
