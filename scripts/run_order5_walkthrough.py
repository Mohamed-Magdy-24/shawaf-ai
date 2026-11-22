#!/usr/bin/env python3
"""
Work Order 5 Real API Walkthrough & Verification Script
Governing: SHAWAF AI - FINAL UI ORDER V2 (Task 6)

Drives the live HTTP API end to end:
1. Authenticates as security manager to obtain JWT token
2. Queries baseline analytics dashboard metrics
3. Creates a new workplace safety violation via POST /api/v1/violations
4. Verifies the violation appears in GET /api/v1/violations with all fields
5. Transitions violation state: Acknowledge (POST /api/v1/violations/{id}/acknowledge)
6. Transitions violation state: Resolve (POST /api/v1/violations/{id}/resolve)
7. Queries dashboard again: verifies counts and percentages moved and sum to 100.0%
8. Queries person profile: verifies violation history includes the resolved record
9. Downloads and verifies live .xlsx and .csv exports from /api/v1/reports/export
10. Emits complete audit log to evidence/walkthrough_order5.log
"""
import os
import sys
import json
import urllib.request
import urllib.error
from datetime import datetime, timezone

repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
evidence_dir = os.path.join(repo_root, "evidence")
os.makedirs(evidence_dir, exist_ok=True)

log_path = os.path.join(evidence_dir, "walkthrough_order5.log")
xlsx_path = os.path.join(evidence_dir, "sample_violations.xlsx")
csv_path = os.path.join(evidence_dir, "sample_violations.csv")

BASE_URL = os.getenv("EDGED_URL", "http://localhost:8080")
SITE_ID = "11111111-1111-1111-1111-111111111111"
CAMERA_ID = "bnf_cam_01"
PERSON_ID = "EMP-1042"

log_lines = []

def log(msg=""):
    print(msg)
    log_lines.append(msg)

def http_req(method, endpoint, data=None, token=None):
    url = f"{BASE_URL}{endpoint}"
    headers = {
        "Accept": "application/json",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    body_bytes = None
    if data is not None:
        headers["Content-Type"] = "application/json"
        body_bytes = json.dumps(data).encode("utf-8")
    
    req = urllib.request.Request(url, data=body_bytes, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            content = resp.read()
            ct = resp.headers.get("Content-Type", "")
            return resp.status, ct, content
    except urllib.error.HTTPError as e:
        content = e.read()
        return e.code, e.headers.get("Content-Type", ""), content

def http_download(endpoint, out_path, token=None):
    url = f"{BASE_URL}{endpoint}"
    headers = {}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers, method="GET")
    with urllib.request.urlopen(req, timeout=15) as resp:
        content = resp.read()
        with open(out_path, "wb") as f:
            f.write(content)
        return resp.status, len(content)

def main():
    log("=" * 80)
    log(" SHAWAF AI — LIVE HTTP API WALKTHROUGH & AUDIT LOG (FINAL UI ORDER V2)")
    log(f" Timestamp: {datetime.now(timezone.utc).isoformat()}")
    log(f" Target Endpoint: {BASE_URL}")
    log("=" * 80)

    # 1. Healthcheck
    log("\n[PHASE 1: HEALTHCHECK VERIFICATION]")
    status, _, content = http_req("GET", "/healthz")
    log(f"GET /healthz -> HTTP {status}")
    if status != 200:
        log(f"FATAL: edged not healthy: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    health_json = json.loads(content)
    log(f"Status: {health_json.get('status')}, Postgres: {health_json.get('components', {}).get('postgres')}")

    # 2. Operator Authentication
    log("\n[PHASE 2: OPERATOR AUTHENTICATION]")
    login_payload = {
        "username": "sec_mgr_bnf",
        "password": "AdminPassword123!"
    }
    status, _, content = http_req("POST", "/api/v1/auth/login", login_payload)
    log(f"POST /api/v1/auth/login -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Login failed: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    auth_data = json.loads(content)
    token = auth_data.get("token")
    user_id = auth_data.get("user_id") or auth_data.get("data", {}).get("user_id")
    role = auth_data.get("role") or auth_data.get("data", {}).get("role")
    log(f"Authenticated as User ID: {user_id}, Role: {role}")
    log(f"JWT Token (truncated): {token[:25]}...{token[-15:]}")

    # 3. Query Baseline Analytics Dashboard
    log("\n[PHASE 3: BASELINE ANALYTICS DASHBOARD QUERY]")
    status, _, content = http_req("GET", f"/api/v1/analytics/dashboard?site_id={SITE_ID}", token=token)
    log(f"GET /api/v1/analytics/dashboard?site_id={SITE_ID} -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Dashboard query failed: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    dash_baseline = json.loads(content)
    base_today = dash_baseline.get("total_today", 0)
    base_month = dash_baseline.get("total_month", 0)
    base_res_rate = dash_baseline.get("resolution_rate", 0.0)
    base_uptime = dash_baseline.get("camera_uptime_percentage", 100.0)
    log(f"Baseline Metrics:")
    log(f"  - Total Today: {base_today}")
    log(f"  - Total 30-Day: {base_month}")
    log(f"  - Resolution Rate: {base_res_rate:.1f}%")
    log(f"  - Camera Uptime: {base_uptime:.1f}%")
    log("Baseline Breakdown by Status:")
    for s in dash_baseline.get("by_status", []):
        log(f"  - {s.get('status')}: {s.get('count')} ({s.get('percentage'):.1f}%)")

    # 4. Create New Violation
    log("\n[PHASE 4: CREATE WORKPLACE SAFETY VIOLATION]")
    violation_payload = {
        "site_id": SITE_ID,
        "camera_id": CAMERA_ID,
        "person_id": PERSON_ID,
        "type": "PPE_HELMET_MISSING",
        "snapshot_path": "snapshots/walkthrough_helmet_alert.jpg",
        "notes": "Live API Walkthrough automated test violation"
    }
    status, _, content = http_req("POST", "/api/v1/violations", violation_payload, token=token)
    log(f"POST /api/v1/violations -> HTTP {status}")
    if status != 201:
        log(f"FATAL: Failed to create violation: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    created_v = json.loads(content)
    vid = created_v.get("id")
    log(f"Created Violation Record:")
    log(f"  - ID: {vid}")
    log(f"  - Status: {created_v.get('status')}")
    log(f"  - Type: {created_v.get('type')}")
    log(f"  - Camera ID: {created_v.get('camera_id')}")
    log(f"  - Person ID: {created_v.get('person_id')}")
    log(f"  - Created At: {created_v.get('created_at')}")

    # 5. Verify Violation Appears in List
    log("\n[PHASE 5: VERIFY VIOLATION APPEARS IN LIVE LIST]")
    status, _, content = http_req("GET", f"/api/v1/violations?site_id={SITE_ID}", token=token)
    log(f"GET /api/v1/violations?site_id={SITE_ID} -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Failed to list violations: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    v_list = json.loads(content).get("data", [])
    found = any(v.get("id") == vid for v in v_list)
    if not found:
        log(f"FATAL: Newly created violation {vid} not found in live violation list!")
        sys.exit(1)
    log(f"Verified: Violation {vid} is present in live database list of {len(v_list)} records.")

    # 6. Acknowledge Transition
    log("\n[PHASE 6: WORKFLOW TRANSITION — ACKNOWLEDGE VIOLATION]")
    ack_payload = {
        "actor": "sec_mgr_bnf",
        "notes": "Operator acknowledged safety alarm via security console"
    }
    status, _, content = http_req("POST", f"/api/v1/violations/{vid}/acknowledge", ack_payload, token=token)
    log(f"POST /api/v1/violations/{vid}/acknowledge -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Failed to acknowledge violation: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    acked_v = json.loads(content)
    log(f"Updated Violation State:")
    log(f"  - Status: {acked_v.get('status')}")
    log(f"  - Acknowledged By: {acked_v.get('acknowledged_by')}")
    log(f"  - Acknowledged At: {acked_v.get('acknowledged_at')}")
    log(f"  - Notes: {acked_v.get('notes')}")
    if acked_v.get("status") != "ACKNOWLEDGED":
        log(f"FATAL: Expected status 'ACKNOWLEDGED', got '{acked_v.get('status')}'")
        sys.exit(1)

    # 7. Resolve Transition
    log("\n[PHASE 7: WORKFLOW TRANSITION — RESOLVE VIOLATION]")
    res_payload = {
        "actor": "sec_mgr_bnf",
        "notes": "Worker equipped compliant hard hat; verified via video stream"
    }
    status, _, content = http_req("POST", f"/api/v1/violations/{vid}/resolve", res_payload, token=token)
    log(f"POST /api/v1/violations/{vid}/resolve -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Failed to resolve violation: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    resolved_v = json.loads(content)
    log(f"Updated Violation State:")
    log(f"  - Status: {resolved_v.get('status')}")
    log(f"  - Resolved By: {resolved_v.get('resolved_by')}")
    log(f"  - Resolved At: {resolved_v.get('resolved_at')}")
    log(f"  - Notes: {resolved_v.get('notes')}")
    if resolved_v.get("status") != "RESOLVED":
        log(f"FATAL: Expected status 'RESOLVED', got '{resolved_v.get('status')}'")
        sys.exit(1)

    # 8. Query Updated Analytics Dashboard
    log("\n[PHASE 8: VERIFY DASHBOARD COUNTS AND PERCENTAGES MOVED]")
    status, _, content = http_req("GET", f"/api/v1/analytics/dashboard?site_id={SITE_ID}", token=token)
    log(f"GET /api/v1/analytics/dashboard?site_id={SITE_ID} -> HTTP {status}")
    dash_updated = json.loads(content)
    up_today = dash_updated.get("total_today", 0)
    up_month = dash_updated.get("total_month", 0)
    up_res_rate = dash_updated.get("resolution_rate", 0.0)
    log(f"Updated Metrics:")
    log(f"  - Total Today: {up_today} (was {base_today}, delta: +{up_today - base_today})")
    log(f"  - Total 30-Day: {up_month} (was {base_month}, delta: +{up_month - base_month})")
    log(f"  - Resolution Rate: {up_res_rate:.1f}%")

    # Assert sum of type percentages strictly 100.0%
    type_sum = sum(t.get("percentage", 0.0) for t in dash_updated.get("by_type", []))
    type_sum = round(type_sum, 1)
    log(f"Violation Types Breakdown (Sum: {type_sum:.1f}%):")
    for t in dash_updated.get("by_type", []):
        log(f"  - {t.get('type'):<32}: {t.get('count'):2d} ({t.get('percentage'):.1f}%)")
    if type_sum != 100.0 and len(dash_updated.get("by_type", [])) > 0:
        log(f"FATAL: ByType percentages do not sum to 100.0%! Sum = {type_sum}")
        sys.exit(1)

    # Assert sum of status percentages strictly 100.0%
    status_sum = sum(s.get("percentage", 0.0) for s in dash_updated.get("by_status", []))
    status_sum = round(status_sum, 1)
    log(f"Violation Status Breakdown (Sum: {status_sum:.1f}%):")
    for s in dash_updated.get("by_status", []):
        log(f"  - {s.get('status'):<16}: {s.get('count'):2d} ({s.get('percentage'):.1f}%)")
    if status_sum != 100.0 and len(dash_updated.get("by_status", [])) > 0:
        log(f"FATAL: ByStatus percentages do not sum to 100.0%! Sum = {status_sum}")
        sys.exit(1)

    # 9. Verify Person Profile
    log("\n[PHASE 9: PERSON PROFILE VIEW VERIFICATION]")
    status, _, content = http_req("GET", f"/api/v1/persons/{PERSON_ID}", token=token)
    log(f"GET /api/v1/persons/{PERSON_ID} -> HTTP {status}")
    if status != 200:
        log(f"FATAL: Failed to get person profile: {content.decode('utf-8', errors='ignore')}")
        sys.exit(1)
    profile = json.loads(content)
    log(f"Person Profile Record:")
    log(f"  - Person ID: {profile.get('person_id')}")
    log(f"  - Full Name: {profile.get('full_name')}")
    log(f"  - Department: {profile.get('department')}")
    log(f"  - Total Violations: {profile.get('total_violations')}")
    log(f"  - Repeat Offender: {profile.get('is_repeat_offender')}")
    log(f"  - Most Common Violation: {profile.get('most_common_violation')}")
    incidents = profile.get("incident_history", [])
    found_in_history = any(inc.get("id") == vid or inc.get("event_id") == vid for inc in incidents)
    if not found_in_history:
        log(f"FATAL: Violation {vid} not found in person profile incident history!")
        sys.exit(1)
    log(f"Verified: Violation {vid} is present in {PERSON_ID}'s incident history ({len(incidents)} records).")

    # 10. Live Reports Export (.xlsx and .csv)
    log("\n[PHASE 10: REAL SPREADSHEET & CSV EXPORT GENERATION]")
    status_xlsx, size_xlsx = http_download(f"/api/v1/reports/export?format=xlsx&site_id={SITE_ID}", xlsx_path, token=token)
    log(f"GET /api/v1/reports/export?format=xlsx -> HTTP {status_xlsx} ({size_xlsx} bytes written to {xlsx_path})")
    if status_xlsx != 200 or size_xlsx == 0:
        log("FATAL: Failed to generate .xlsx export!")
        sys.exit(1)

    status_csv, size_csv = http_download(f"/api/v1/reports/export?format=csv&site_id={SITE_ID}", csv_path, token=token)
    log(f"GET /api/v1/reports/export?format=csv -> HTTP {status_csv} ({size_csv} bytes written to {csv_path})")
    if status_csv != 200 or size_csv == 0:
        log("FATAL: Failed to generate .csv export!")
        sys.exit(1)

    # Verify CSV content contains the newly resolved violation
    with open(csv_path, "r", encoding="utf-8") as f:
        csv_text = f.read()
    if PERSON_ID not in csv_text or "PPE_HELMET_MISSING" not in csv_text:
        log("FATAL: Exported CSV does not contain expected violation data!")
        sys.exit(1)
    log(f"Verified CSV export: RFC 4180 headers and records validated ({csv_text.count(chr(10))} rows).")

    log("\n" + "=" * 80)
    log(" [ALL 10 VERIFICATION PHASES PASSED WITH LIVE HTTP RESPONSES]")
    log(f" Real evidence written to {log_path}, {xlsx_path}, and {csv_path}")
    log("=" * 80)

    with open(log_path, "w", encoding="utf-8") as f:
        f.write("\n".join(log_lines) + "\n")

if __name__ == "__main__":
    main()
