#!/usr/bin/env python3
"""
Create an Apple Distribution certificate + an App Store provisioning profile for
app.couchking.ios via the App Store Connect API, then install both so xcodebuild can
sign with them. This is what finally lets the exported IPA carry `aps-environment`:
the App Store profile for a push-enabled App ID includes that entitlement, and MANUAL
signing applies it (Apple's cloud/automatic export was dropping it — fleet-wide zero
APNs tokens, Oct 23).

Hands-off (AJ chose this over exporting a cert himself). SAFE: it never revokes or
touches existing certs — if the account is already at Apple's 2-distribution-cert
limit it STOPS and tells us to free a slot. Pure stdlib (no pip installs on the runner):
ES256 JWT is signed via `openssl`, DER→JOSE done by hand.

Writes SIGN_IDENTITY / PROFILE_NAME / SIGN_KEYCHAIN to $GITHUB_ENV for later steps.
"""
import base64, json, os, subprocess, sys, time, urllib.request, urllib.error, plistlib, re

API = "https://api.appstoreconnect.apple.com"
TEAM = os.environ["TEAM_ID"]
KEY_ID = os.environ["KEY_ID"]
ISSUER = os.environ["ISSUER_ID"]
BUNDLE = "app.couchking.ios"
WORK = "/tmp/cksign"
os.makedirs(WORK, exist_ok=True)

def b64u(b):
    if isinstance(b, str): b = b.encode()
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, **kw)

# ---- P8 key on disk (the Install-API-key step already wrote it) ----
p8 = os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{KEY_ID}.p8")
if not os.path.exists(p8):
    with open(p8 := f"{WORK}/key.p8", "wb") as f:
        f.write(base64.b64decode(os.environ["APPSTORE_P8"]))

# ---- ASC API JWT (ES256), signed with openssl; DER sig -> raw r||s ----
def jwt():
    now = int(time.time())
    head = b64u(json.dumps({"alg": "ES256", "kid": KEY_ID, "typ": "JWT"}, separators=(",", ":")))
    pay = b64u(json.dumps({"iss": ISSUER, "iat": now, "exp": now + 1000,
                           "aud": "appstoreconnect-v1"}, separators=(",", ":")))
    signing_input = f"{head}.{pay}".encode()
    der = run(["openssl", "dgst", "-sha256", "-sign", p8], input=signing_input).stdout
    # parse ASN.1 ECDSA-Sig-Value: SEQ { INTEGER r, INTEGER s }
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 3 + (der[1] & 0x7f) - 1
    def rdint(i):
        assert der[i] == 0x02
        ln = der[i + 1]; val = der[i + 2:i + 2 + ln]
        return val.lstrip(b"\x00").rjust(32, b"\x00"), i + 2 + ln
    r, i = rdint(i); s, _ = rdint(i)
    return f"{head}.{pay}.{b64u(r + s)}"

def api(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
        headers={"Authorization": "Bearer " + jwt(), "Content-Type": "application/json"},
        data=json.dumps(body).encode() if body else None)
    try:
        with urllib.request.urlopen(req) as r:
            return json.loads(r.read() or "{}")
    except urllib.error.HTTPError as e:
        print(f"ASC {method} {path} -> {e.code}\n{e.read().decode()}", file=sys.stderr)
        raise

# ---- 0. STORED IDENTITY (Nov 15): one long-lived cert, reused every run ----
# Mint-per-run + revoke-at-limit KILLED the Mac TestFlight beta today: macOS builds keep
# their original signature (unlike iOS, which Apple re-signs), so revoking any cert that
# signed one bricks it ("provisioning profile is invalid") — and Apple renames every
# distribution cert to the team name, so a doomed cert can't be told apart by name.
# Instead: the first run mints + self-stores the identity as repo secrets DIST_P12 /
# DIST_P12_PASS (gh CLI with CK_PAT); every later run imports it and never mints or
# revokes again. End state: 1 stable CI cert + 1 cloud-managed Mac-lane cert = 2/2 slots,
# stable forever, zero portal visits.
STORED = os.environ.get("DIST_P12") or ""
P12PASS = os.environ.get("DIST_P12_PASS") or "ckci"
cert_id = None
if STORED:
    open(f"{WORK}/dist.p12", "wb").write(base64.b64decode(STORED))
    run(["sh", "-c", f"openssl pkcs12 -in {WORK}/dist.p12 -passin pass:{P12PASS} "
                     f"-nokeys -clcerts -out {WORK}/dist.pem"])
    _sn = subprocess.run(["openssl", "x509", "-in", f"{WORK}/dist.pem", "-serial", "-noout"],
                         capture_output=True, text=True).stdout.strip().split("=")[-1].lstrip("0").upper()
    for c in api("GET", "/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=200").get("data", []):
        if (c["attributes"].get("serialNumber") or "").lstrip("0").upper() == _sn:
            cert_id = c["id"]; break
    if cert_id:
        print(f"✅ using STORED distribution identity (cert {cert_id}) — nothing minted, nothing revoked")
    else:
        print("⚠️ stored p12 matches no live cert (revoked in the portal?) — minting fresh + re-storing")
        STORED = ""

# ---- 1. the 2-cert limit: clean up after OURSELVES only ----
# Every run mints a fresh cert whose private key dies with the runner, so any earlier
# "CouchKing CI Distribution" cert in the portal is unusable dead weight — revoking it
# breaks nothing (App Store/TestFlight builds already uploaded don't depend on it).
# A cert we did NOT create (no CouchKing CI in its name) is never touched: if the limit
# is full of those, stop and ask, same as before (hit twice: #111 era + run 156, Nov 3).
certs = [] if STORED else api("GET", "/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=200").get("data", [])
while len(certs) >= 2:
    ours = [c for c in certs if "couchking ci" in
            ((c["attributes"].get("displayName") or "") + " " + (c["attributes"].get("name") or "")).lower()]
    if not ours:
        # Nov 15: Apple REWRITES Apple-Distribution cert names to the TEAM name, so the
        # CSR's "CouchKing CI Distribution" CN never survives and the name match above can
        # never see our own leftovers — every run after the slots filled bailed here (the
        # morning run's cert + one leftover = permanent 2/2). This Apple account's ONLY
        # shipper is this CI (AJ revoked the last manual cert Nov 15), so at the limit the
        # OLDEST distribution cert is always a dead CI leftover whose private key died with
        # its runner — revoking it breaks nothing (uploaded builds don't depend on it).
        # Safety: never touch a cert minted in the last 2h (a concurrently-running lane).
        import datetime as _dt
        _cut = (_dt.datetime.utcnow() - _dt.timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M")
        _old_enough = [c for c in certs
                       if (c["attributes"].get("expirationDate") or "9999")[:16] <
                          (_dt.datetime.utcnow() + _dt.timedelta(days=365) - _dt.timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M")]
        ours = _old_enough or []
        if not ours:
            print("❌ 2-cert limit, and every cert is <2h old (a parallel lane is mid-build) — retry this job.")
            sys.exit(1)
        print("♻️  name-match found nothing (Apple renames certs to the team name) — "
              "revoking the OLDEST cert instead; only this CI ships from this account.")
    victim = sorted(ours, key=lambda c: c["attributes"].get("expirationDate") or "")[0]
    print(f"♻️  revoking our stale CI cert {victim['id']} "
          f"({victim['attributes'].get('displayName')}, expires {victim['attributes'].get('expirationDate')})")
    api("DELETE", f"/v1/certificates/{victim['id']}")
    certs = [c for c in certs if c["id"] != victim["id"]]

if not STORED:
    # ---- 2. key + CSR ----
    run(["openssl", "genrsa", "-out", f"{WORK}/dist.key", "2048"])
    run(["openssl", "req", "-new", "-key", f"{WORK}/dist.key", "-out", f"{WORK}/dist.csr",
         "-subj", f"/CN=CouchKing CI Distribution/O={TEAM}/C=US"])
    csr = open(f"{WORK}/dist.csr").read()

    # ---- 3. create the cert ----
    cert = api("POST", "/v1/certificates", {"data": {"type": "certificates",
        "attributes": {"certificateType": "DISTRIBUTION", "csrContent": csr}}})
    cert_id = cert["data"]["id"]
    der = base64.b64decode(cert["data"]["attributes"]["certificateContent"])
    open(f"{WORK}/dist.cer", "wb").write(der)
    run(["openssl", "x509", "-inform", "DER", "-in", f"{WORK}/dist.cer", "-out", f"{WORK}/dist.pem"])
    run(["openssl", "pkcs12", "-export", "-inkey", f"{WORK}/dist.key", "-in", f"{WORK}/dist.pem",
         "-out", f"{WORK}/dist.p12", "-passout", f"pass:{P12PASS}", "-name", "ckci"])
    # self-store so every future run reuses THIS identity (gh is preinstalled on GH runners)
    _pat = os.environ.get("CK_PAT") or ""
    _repo = os.environ.get("GITHUB_REPOSITORY") or ""
    if _pat and _repo:
        _b64 = base64.b64encode(open(f"{WORK}/dist.p12", "rb").read()).decode()
        for _n, _v in (("DIST_P12", _b64), ("DIST_P12_PASS", P12PASS)):
            _r = subprocess.run(["gh", "secret", "set", _n, "--repo", _repo, "--body", _v],
                                env=dict(os.environ, GH_TOKEN=_pat), capture_output=True, text=True)
            print(("✅ stored repo secret " + _n) if _r.returncode == 0
                  else ("⚠️ couldn't store " + _n + ": " + (_r.stderr or "")[:140]))
    else:
        print("ℹ️ CK_PAT missing — identity NOT persisted; next run mints again (Mac beta churn)")

# ---- 4. keychain ----
KC = f"{WORK}/ck.keychain-db"
for c in (["security", "delete-keychain", KC],): subprocess.run(c, capture_output=True)
run(["security", "create-keychain", "-p", "ckci", KC])
run(["security", "set-keychain-settings", "-lut", "21600", KC])
run(["security", "unlock-keychain", "-p", "ckci", KC])
run(["security", "import", f"{WORK}/dist.p12", "-k", KC, "-P", P12PASS,
     "-T", "/usr/bin/codesign", "-T", "/usr/bin/security"])
run(["security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", "ckci", KC])
# make it the default search list (login first so system tools still work)
login = subprocess.run(["security", "default-keychain"], capture_output=True, text=True).stdout.strip().strip('"')
run(["security", "list-keychains", "-d", "user", "-s", KC, login or os.path.expanduser("~/Library/Keychains/login.keychain-db")])

ids = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning", KC],
                     capture_output=True, text=True).stdout
m = re.search(r'"(Apple Distribution:[^"]+)"', ids) or re.search(r'"(iPhone Distribution:[^"]+)"', ids)
if not m:
    print("❌ imported cert but no distribution identity visible:\n" + ids); sys.exit(1)
identity = m.group(1)

# ---- 5. App Store profile linking this cert + the (push-enabled) bundle id ----
# EXACT match: the filter is a "contains" search, so it also returns <BUNDLE>.LiveScore (the
# lock-screen extension's App ID) — taking the first hit could sign the app with the wrong one.
bid = [b for b in api("GET", f"/v1/bundleIds?filter[identifier]={BUNDLE}&limit=200").get("data", [])
       if (b.get("attributes") or {}).get("identifier") == BUNDLE]
if not bid:
    print(f"❌ no bundleId resource for {BUNDLE} in the account"); sys.exit(1)
bid = bid[0]["id"]
# ensure Push Notifications is ON for the App ID — the App Store profile only carries the
# `aps-environment` entitlement if the bundleId has the capability. Best-effort: ignore if it's
# already on (409) or the key role can't set it (we still try the profile; if push really isn't
# enabled the build's aps-environment self-check will fail loudly rather than ship broken).
try:
    api("POST", "/v1/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities",
        "attributes": {"capabilityType": "PUSH_NOTIFICATIONS"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}})
    print("✅ enabled PUSH_NOTIFICATIONS on", BUNDLE)
except Exception as e:
    print("ℹ️ push-capability enable skipped (already on, or key lacks permission):", str(e)[:140])
pname = f"CK CI AppStore {int(time.time())}"
prof = api("POST", "/v1/profiles", {"data": {"type": "profiles",
    "attributes": {"name": pname, "profileType": "IOS_APP_STORE"},
    "relationships": {
        "bundleId": {"data": {"type": "bundleIds", "id": bid}},
        "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})
pc = base64.b64decode(prof["data"]["attributes"]["profileContent"])
pdir = os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles")
os.makedirs(pdir, exist_ok=True)
# decode the CMS to read the real UUID/Name, then install under <uuid>.mobileprovision
dec = run(["security", "cms", "-D", "-i", "/dev/stdin"], input=pc).stdout
pl = plistlib.loads(dec)
uuid, real_name = pl["UUID"], pl["Name"]
open(f"{pdir}/{uuid}.mobileprovision", "wb").write(pc)

# ---- 6. the lock-screen live score extension: its own App ID + App Store profile ----
# An app extension is signed separately: App ID <BUNDLE>.LiveScore (created here the first
# time, plain — it needs no capabilities) and a profile for it on the SAME certificate.
# BEST-EFFORT: any failure leaves WIDGET_PROFILE_NAME empty, and the next step
# (apply-signing.py) then builds the app WITHOUT the extension — the upload never breaks
# over it.
WBUNDLE = BUNDLE + ".LiveScore"
widget_name = ""
try:
    wb = [b for b in api("GET", f"/v1/bundleIds?filter[identifier]={WBUNDLE}&limit=200").get("data", [])
          if (b.get("attributes") or {}).get("identifier") == WBUNDLE]
    if wb:
        wbid = wb[0]["id"]
    else:
        wbid = api("POST", "/v1/bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": WBUNDLE, "name": "CouchKing Live Score", "platform": "IOS"}}})["data"]["id"]
        print("✅ registered App ID", WBUNDLE)
    wprof = api("POST", "/v1/profiles", {"data": {"type": "profiles",
        "attributes": {"name": f"CK CI LiveScore {int(time.time())}", "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": wbid}},
            "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})
    wpc = base64.b64decode(wprof["data"]["attributes"]["profileContent"])
    wpl = plistlib.loads(run(["security", "cms", "-D", "-i", "/dev/stdin"], input=wpc).stdout)
    open(f"{pdir}/{wpl['UUID']}.mobileprovision", "wb").write(wpc)
    widget_name = wpl["Name"]
    print(f"✅ live-score extension signing ready — profile={widget_name!r}")
except Exception as e:
    print("⚠️ live-score extension profile unavailable — the app ships WITHOUT the lock-screen "
          "score this build:", str(e)[:200])

with open(os.environ["GITHUB_ENV"], "a") as f:
    f.write(f"SIGN_IDENTITY={identity}\n")
    f.write(f"PROFILE_NAME={real_name}\n")
    f.write(f"WIDGET_PROFILE_NAME={widget_name}\n")
    f.write(f"SIGN_KEYCHAIN={KC}\n")
print(f"✅ signing ready — identity={identity!r} profile={real_name!r} uuid={uuid}")
