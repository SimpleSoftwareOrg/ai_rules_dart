#!/usr/bin/env bash
set -euo pipefail
python3 - <<'PY'
import json
import os
import urllib.request
import urllib.error

issues = [1590, 1616, 1643, 1773, 1832, 1839, 1848]
headers = {"Accept": "application/vnd.github+json", "User-Agent": "issue-triage"}
tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
if tok:
    headers["Authorization"] = f"Bearer {tok}"

def get(url):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode("utf-8"))

for n in issues:
    base = f"https://api.github.com/repos/SimpleSoftwareOrg/ai_rules_dart/issues/{n}"
    try:
        d = get(base)
        labels = [l["name"] for l in d.get("labels", [])]
        print(f"=== #{n} [{d['state']}] {d['title']} ===")
        print(f"created={d['created_at']} updated={d['updated_at']} comments={d['comments']} labels={labels}")
        if d.get("closed_at"):
            print(f"closed={d['closed_at']} state_reason={d.get('state_reason')}")
        body = (d.get("body") or "").strip()
        if len(body) > 8000:
            print(body[:8000] + "\n... [TRUNCATED]")
        else:
            print(body)
        if d.get("comments", 0) > 0:
            cs = get(base + "/comments?per_page=30")
            for i, c in enumerate(cs, 1):
                cb = (c.get("body") or "").strip()
                if len(cb) > 2500:
                    cb = cb[:2500] + "\n... [TRUNCATED]"
                print(f"--- comment {i} ({c['created_at']}) ---")
                print(cb)
        print()
    except urllib.error.HTTPError as e:
        print(f"=== #{n} HTTP {e.code} {e.reason} ===")
        print(e.read().decode("utf-8", "replace")[:500])
        print()
PY
