#!/usr/bin/env python3
"""Submit an Argus App Store version for review through the App Store Connect API.

Reads the API key from the environment (APPSTORE_KEY_ID, APPSTORE_ISSUER_ID,
APPSTORE_PRIVATE_KEY) and never prints it. Changes only the version record:
no availability, pricing, tax, banking or agreement endpoints are called.
"""
import json, os, sys, time, urllib.error, urllib.parse, urllib.request
import jwt  # PyJWT

APP_ID = os.environ.get("APP_ID", "6793740171")
VERSION = os.environ["VERSION"]            # e.g. 1.0.7
BUILD = os.environ["BUILD"]                # e.g. 50
WHATS_NEW = os.environ["WHATS_NEW"]
SUBMIT = os.environ.get("SUBMIT", "false").lower() == "true"
BASE = "https://api.appstoreconnect.apple.com"

assert "\u2014" not in WHATS_NEW, "no em dashes in release notes"


def token():
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["APPSTORE_ISSUER_ID"], "iat": now, "exp": now + 15 * 60,
         "aud": "appstoreconnect-v1"},
        os.environ["APPSTORE_PRIVATE_KEY"], algorithm="ES256",
        headers={"kid": os.environ["APPSTORE_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None, ok=(200, 201, 204)):
    url = path if path.startswith("http") else BASE + path
    req = urllib.request.Request(url, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f"Bearer {token()}",
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode()[:1500]
        sys.exit(f"{method} {path} -> HTTP {e.code}: {detail}")


def say(msg): print(msg, flush=True)


# 1. Find or create the App Store version. Reuse an editable record (for example
# a stray 1.0.6) by renaming it instead of leaving it behind.
EDITABLE = "PREPARE_FOR_SUBMISSION,DEVELOPER_REJECTED,REJECTED,METADATA_REJECTED,INVALID_BINARY"
versions = call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=IOS"
                       f"&filter[appStoreState]={EDITABLE}&limit=20")["data"]
match = next((v for v in versions if v["attributes"]["versionString"] == VERSION), None)
if match is None and versions:
    match = versions[0]
    say(f"Renaming editable version {match['attributes']['versionString']} to {VERSION}")
    call("PATCH", f"/v1/appStoreVersions/{match['id']}",
         {"data": {"type": "appStoreVersions", "id": match["id"],
                   "attributes": {"versionString": VERSION}}})
if match is None:
    say(f"Creating version {VERSION}")
    match = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "AFTER_APPROVAL"},
        "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})["data"]
vid = match["id"]
say(f"Version {VERSION} id {vid}")

# 4a. Automatic release after approval.
call("PATCH", f"/v1/appStoreVersions/{vid}", {"data": {
    "type": "appStoreVersions", "id": vid, "attributes": {"releaseType": "AFTER_APPROVAL"}}})

# 2. Wait for build VERSION (BUILD) to be VALID, then attach it.
build = None
for attempt in range(60):
    q = urllib.parse.urlencode({"filter[app]": APP_ID, "filter[version]": BUILD,
                                "filter[preReleaseVersion.version]": VERSION, "limit": 5})
    found = call("GET", f"/v1/builds?{q}")["data"]
    if found and found[0]["attributes"]["processingState"] == "VALID" and not found[0]["attributes"]["expired"]:
        build = found[0]; break
    say(f"Build {BUILD} not VALID yet ({found[0]['attributes']['processingState'] if found else 'not listed'})")
    time.sleep(30)
if build is None:
    sys.exit(f"Build {VERSION} ({BUILD}) never became VALID")
call("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build",
     {"data": {"type": "builds", "id": build["id"]}})
say(f"Attached build {BUILD} ({build['id']})")

# 4b. Export compliance: the app declares ITSAppUsesNonExemptEncryption = NO
# (standard HTTPS only), the same answer as earlier versions.
if build["attributes"].get("usesNonExemptEncryption") is None:
    call("PATCH", f"/v1/builds/{build['id']}", {"data": {
        "type": "builds", "id": build["id"], "attributes": {"usesNonExemptEncryption": False}}})
    say("Export compliance: no non-exempt encryption")

# 3. What's New for en-US.
locs = call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50")["data"]
en = next((l for l in locs if l["attributes"]["locale"] == "en-US"), None)
if en is None:
    sys.exit("No en-US localization on this version; refusing to guess the listing text")
call("PATCH", f"/v1/appStoreVersionLocalizations/{en['id']}", {"data": {
    "type": "appStoreVersionLocalizations", "id": en["id"], "attributes": {"whatsNew": WHATS_NEW}}})
for l in locs:
    if l["attributes"]["locale"] != "en-US" and not l["attributes"].get("whatsNew"):
        say(f"Note: locale {l['attributes']['locale']} has no What's New")
say("What's New set for en-US")

if not SUBMIT:
    say("SUBMIT is false: stopping before review submission.")
    sys.exit(0)

# 5. Submit for review (reuse an open submission if one exists).
subs = call("GET", f"/v1/apps/{APP_ID}/reviewSubmissions?filter[platform]=IOS"
                   f"&filter[state]=READY_FOR_REVIEW&limit=5")["data"]
if subs:
    sub = subs[0]
else:
    sub = call("POST", "/v1/reviewSubmissions", {"data": {
        "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
        "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})["data"]
items = call("GET", f"/v1/reviewSubmissions/{sub['id']}/items?limit=20")["data"]
if not items:
    call("POST", "/v1/reviewSubmissionItems", {"data": {
        "type": "reviewSubmissionItems",
        "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                          "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {
    "type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
state = call("GET", f"/v1/appStoreVersions/{vid}")["data"]["attributes"]["appStoreState"]
say(f"Submitted. Version {VERSION} state: {state}")
