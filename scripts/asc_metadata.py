#!/usr/bin/env python3
"""Push Argus App Store listing metadata and screenshots through the App Store Connect API.

Reads the API key from the environment (APPSTORE_KEY_ID, APPSTORE_ISSUER_ID,
APPSTORE_PRIVATE_KEY) and never prints it. Changes only version, localization,
screenshot, and reviewSubmission records: no availability, pricing, tax,
banking or agreement endpoints are called.
"""
import glob, hashlib, json, os, sys, time, urllib.error, urllib.parse, urllib.request

APP_ID = os.environ.get("APP_ID", "6793740171")
VERSION = os.environ.get("VERSION", "")
METADATA_PATH = os.environ.get("METADATA_PATH", "docs/app-store-metadata.json")
SCREENSHOTS_DIR = os.environ.get("SCREENSHOTS_DIR", "").strip()
CANCEL_IF_IN_REVIEW = os.environ.get("CANCEL_IF_IN_REVIEW", "false").lower() == "true"
RESUBMIT = os.environ.get("RESUBMIT", "false").lower() == "true"
VALIDATE_ONLY = os.environ.get("VALIDATE_ONLY", "false").lower() == "true"
BASE = "https://api.appstoreconnect.apple.com"

LIMITS = {
    "subtitle": 30,
    "keywords": 100,
    "promotionalText": 170,
    "description": 4000,
    "whatsNew": 4000,
}
EDITABLE_VERSION = {
    "PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
    "METADATA_REJECTED", "INVALID_BINARY",
}
IN_REVIEW_VERSION = {"WAITING_FOR_REVIEW", "IN_REVIEW"}
EDITABLE_INFO = {
    "PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
    "METADATA_REJECTED", "WAITING_FOR_REVIEW",
}
DISPLAY_TYPE = "APP_IPHONE_67"
STALE_DISPLAY_TYPE = "APP_IPHONE_65"


def say(msg): print(msg, flush=True)


def load_metadata(path):
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    if "\u2014" in raw:
        sys.exit(f"{path} contains an em dash; refusing to upload")
    try:
        meta = json.loads(raw)
    except json.JSONDecodeError as e:
        sys.exit(f"{path} is not valid JSON: {e}")
    if not isinstance(meta, dict):
        sys.exit(f"{path} must be a JSON object")
    locale = meta.get("locale")
    if locale != "en-US":
        sys.exit(f"{path} locale must be en-US, got {locale!r}")
    for field, limit in LIMITS.items():
        value = meta.get(field)
        if not isinstance(value, str) or not value.strip():
            sys.exit(f"{path} is missing {field}")
        if "\u2014" in value:
            sys.exit(f"{field} contains an em dash; refusing to upload")
        if len(value) > limit:
            sys.exit(f"{field} is {len(value)} characters; Apple limit is {limit}")
        say(f"{field}: {len(value)}/{limit}")
    return meta


def token():
    import jwt  # PyJWT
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
            if r.status not in ok:
                sys.exit(f"{method} {path} -> HTTP {r.status}")
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode()[:1500]
        sys.exit(f"{method} {path} -> HTTP {e.code}: {detail}")


def version_state(record):
    attrs = record.get("attributes") or {}
    return attrs.get("appStoreState") or attrs.get("appVersionState") or ""


def info_state(record):
    attrs = record.get("attributes") or {}
    return attrs.get("state") or attrs.get("appStoreState") or ""


def find_version():
    q = urllib.parse.urlencode({
        "filter[platform]": "IOS",
        "filter[versionString]": VERSION,
        "limit": "10",
    })
    versions = call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?{q}").get("data") or []
    match = next((v for v in versions if (v.get("attributes") or {}).get("versionString") == VERSION), None)
    if match is None:
        sys.exit(f"App Store version {VERSION} was not found for app {APP_ID}")
    return match


def cancel_active_submissions():
    subs = call("GET", f"/v1/apps/{APP_ID}/reviewSubmissions?filter[platform]=IOS"
                       f"&filter[state]=WAITING_FOR_REVIEW,IN_REVIEW,UNRESOLVED_ISSUES&limit=10").get("data") or []
    if not subs:
        say("No active review submissions listed; waiting for the version to become editable")
    for sub in subs:
        sub_id = sub["id"]
        state = (sub.get("attributes") or {}).get("state")
        say(f"Canceling review submission {sub_id} ({state})")
        call("PATCH", f"/v1/reviewSubmissions/{sub_id}", {"data": {
            "type": "reviewSubmissions", "id": sub_id, "attributes": {"canceled": True}}})


def wait_until_editable(vid):
    state = ""
    for attempt in range(1, 37):
        record = call("GET", f"/v1/appStoreVersions/{vid}")["data"]
        state = version_state(record)
        say(f"Version state after cancel ({attempt}/36): {state}")
        if state in EDITABLE_VERSION:
            return record
        time.sleep(5)
    sys.exit(f"Version {VERSION} did not become editable after cancel; last state {state}")


def pick_app_info():
    infos = call("GET", f"/v1/apps/{APP_ID}/appInfos?limit=10").get("data") or []
    ranked = []
    for info in infos:
        state = info_state(info)
        say(f"appInfo {info['id']} state {state}")
        if state in EDITABLE_INFO:
            ranked.append(info)
    if not ranked:
        sys.exit("No editable appInfo record found for subtitle update")
    preferred = next((i for i in ranked if info_state(i) == "PREPARE_FOR_SUBMISSION"), None)
    return preferred or ranked[0]


def update_subtitle(subtitle):
    info = pick_app_info()
    locs = call("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations?limit=50").get("data") or []
    en = next((l for l in locs if (l.get("attributes") or {}).get("locale") == "en-US"), None)
    if en is None:
        sys.exit("No en-US appInfo localization; refusing to guess the listing text")
    call("PATCH", f"/v1/appInfoLocalizations/{en['id']}", {"data": {
        "type": "appInfoLocalizations", "id": en["id"], "attributes": {"subtitle": subtitle}}})
    say("Subtitle set for en-US")


def version_localization(vid):
    locs = call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50").get("data") or []
    en = next((l for l in locs if (l.get("attributes") or {}).get("locale") == "en-US"), None)
    if en is None:
        sys.exit("No en-US localization on this version; refusing to guess the listing text")
    return en


def update_version_copy(loc_id, meta):
    call("PATCH", f"/v1/appStoreVersionLocalizations/{loc_id}", {"data": {
        "type": "appStoreVersionLocalizations", "id": loc_id, "attributes": {
            "description": meta["description"],
            "keywords": meta["keywords"],
            "promotionalText": meta["promotionalText"],
            "whatsNew": meta["whatsNew"],
        }}})
    say("Description, keywords, promotional text, and What's New set for en-US")


def list_screenshots(set_id):
    return call("GET", f"/v1/appScreenshotSets/{set_id}/appScreenshots?limit=50").get("data") or []


def delete_screenshots(set_id, display_type):
    shots = list_screenshots(set_id)
    say(f"Deleting {len(shots)} existing screenshot(s) in {display_type}")
    for shot in shots:
        call("DELETE", f"/v1/appScreenshots/{shot['id']}")


def upload_chunk(op, data):
    offset = int(op["offset"])
    length = int(op["length"])
    chunk = data[offset:offset + length]
    headers = {h["name"]: h["value"] for h in (op.get("requestHeaders") or [])}
    req = urllib.request.Request(op["url"], data=chunk, method=op["method"], headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            r.read()
    except urllib.error.HTTPError as e:
        detail = e.read().decode()[:500]
        sys.exit(f"Screenshot chunk upload failed: HTTP {e.code}: {detail}")


def wait_for_screenshot(sid, file_name):
    state = ""
    errors = []
    for attempt in range(1, 41):
        record = call("GET", f"/v1/appScreenshots/{sid}")["data"]
        delivery = (record.get("attributes") or {}).get("assetDeliveryState") or {}
        state = delivery.get("state") or ""
        errors = delivery.get("errors") or []
        say(f"{file_name} delivery ({attempt}/40): {state}")
        if state == "COMPLETE":
            return
        if state == "FAILED":
            sys.exit(f"{file_name} screenshot processing FAILED: {json.dumps(errors)}")
        time.sleep(3)
    sys.exit(f"{file_name} screenshot did not reach COMPLETE; last state {state}")


def upload_screenshots(loc_id, directory):
    paths = sorted(glob.glob(os.path.join(directory, "*.png")))
    if not paths:
        say(f"SCREENSHOTS_DIR {directory} has no PNG files; skipping screenshots")
        return
    say(f"Uploading {len(paths)} screenshot(s) from {directory}")
    sets = call("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/appScreenshotSets?limit=50").get("data") or []
    by_type = {}
    for item in sets:
        display = (item.get("attributes") or {}).get("screenshotDisplayType")
        say(f"Existing screenshot set {item['id']} display type {display}")
        if display:
            by_type[display] = item
    target = by_type.get(DISPLAY_TYPE)
    if target is None:
        say(f"Creating {DISPLAY_TYPE} screenshot set")
        target = call("POST", "/v1/appScreenshotSets", {"data": {
            "type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": DISPLAY_TYPE},
            "relationships": {"appStoreVersionLocalization": {"data": {
                "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]
    delete_screenshots(target["id"], DISPLAY_TYPE)
    stale = by_type.get(STALE_DISPLAY_TYPE)
    if stale is not None:
        delete_screenshots(stale["id"], STALE_DISPLAY_TYPE)
    uploaded_ids = []
    for path in paths:
        file_name = os.path.basename(path)
        with open(path, "rb") as f:
            data = f.read()
        say(f"Reserving {file_name} ({len(data)} bytes)")
        reserved = call("POST", "/v1/appScreenshots", {"data": {
            "type": "appScreenshots",
            "attributes": {"fileName": file_name, "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {
                "type": "appScreenshotSets", "id": target["id"]}}}}})["data"]
        sid = reserved["id"]
        operations = (reserved.get("attributes") or {}).get("uploadOperations") or []
        if not operations:
            sys.exit(f"No uploadOperations returned for {file_name}")
        for op in operations:
            upload_chunk(op, data)
        checksum = hashlib.md5(data).hexdigest()
        call("PATCH", f"/v1/appScreenshots/{sid}", {"data": {
            "type": "appScreenshots", "id": sid,
            "attributes": {"uploaded": True, "sourceFileChecksum": checksum}}})
        wait_for_screenshot(sid, file_name)
        uploaded_ids.append(sid)
        say(f"Uploaded {file_name} as {sid}")
    call("PATCH", f"/v1/appScreenshotSets/{target['id']}/relationships/appScreenshots", {
        "data": [{"type": "appScreenshots", "id": sid} for sid in uploaded_ids]})
    say(f"Screenshot order set for {DISPLAY_TYPE}")


def item_version_id(item):
    rel = ((item.get("relationships") or {}).get("appStoreVersion") or {}).get("data") or {}
    return rel.get("id")


def resubmit(vid):
    subs = call("GET", f"/v1/apps/{APP_ID}/reviewSubmissions?filter[platform]=IOS"
                       f"&filter[state]=READY_FOR_REVIEW&limit=5").get("data") or []
    if subs:
        sub = subs[0]
        say(f"Reusing READY_FOR_REVIEW submission {sub['id']}")
    else:
        sub = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})["data"]
        say(f"Created review submission {sub['id']}")
    payload = call("GET", f"/v1/reviewSubmissions/{sub['id']}/items?limit=20&include=appStoreVersion")
    items = payload.get("data") or []
    present = {item_version_id(item) for item in items}
    for included in payload.get("included") or []:
        if included.get("type") == "appStoreVersions":
            present.add(included.get("id"))
    if vid not in present:
        say(f"Adding version {vid} to review submission {sub['id']}")
        call("POST", "/v1/reviewSubmissionItems", {"data": {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
    else:
        say(f"Version {vid} is already in review submission {sub['id']}")
    call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {
        "type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
    state = ""
    for attempt in range(1, 7):
        state = version_state(call("GET", f"/v1/appStoreVersions/{vid}")["data"])
        say(f"Version state after submit ({attempt}/6): {state}")
        if state == "WAITING_FOR_REVIEW":
            say(f"Submitted. Version {VERSION} state: {state}")
            return
        time.sleep(5)
    sys.exit(f"Version {VERSION} did not reach WAITING_FOR_REVIEW after submit; last state {state}")


def main():
    meta = load_metadata(METADATA_PATH)
    if VALIDATE_ONLY:
        say("VALIDATE_ONLY is true: metadata is valid, stopping before App Store Connect.")
        return
    if not VERSION:
        sys.exit("VERSION is required")
    for name in ("APPSTORE_KEY_ID", "APPSTORE_ISSUER_ID", "APPSTORE_PRIVATE_KEY"):
        if not os.environ.get(name):
            sys.exit(f"{name} is required")

    version = find_version()
    vid = version["id"]
    state = version_state(version)
    say(f"Version {VERSION} id {vid} state {state}")

    if state in IN_REVIEW_VERSION:
        if not CANCEL_IF_IN_REVIEW:
            sys.exit(f"Version {VERSION} is in review ({state}). "
                     "Set CANCEL_IF_IN_REVIEW=true to cancel the active submission and continue.")
        cancel_active_submissions()
        version = wait_until_editable(vid)
        state = version_state(version)
        say(f"Version {VERSION} is editable again ({state})")
    elif state not in EDITABLE_VERSION:
        sys.exit(f"Version {VERSION} is not editable (state {state})")

    update_subtitle(meta["subtitle"])
    loc = version_localization(vid)
    update_version_copy(loc["id"], meta)

    if SCREENSHOTS_DIR:
        if not os.path.isdir(SCREENSHOTS_DIR):
            sys.exit(f"SCREENSHOTS_DIR {SCREENSHOTS_DIR} is not a directory")
        upload_screenshots(loc["id"], SCREENSHOTS_DIR)
    else:
        say("SCREENSHOTS_DIR is unset: skipping screenshots")

    if RESUBMIT:
        resubmit(vid)
    else:
        say("RESUBMIT is false: stopping before review submission.")


if __name__ == "__main__":
    main()
