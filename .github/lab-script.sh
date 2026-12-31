#!/usr/bin/env bash
set -euo pipefail
python3 - <<'PY'
import json, os, urllib.request
headers = {"Accept": "application/vnd.github+json", "User-Agent": "issue-triage"}
tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
if tok:
    headers["Authorization"] = f"Bearer {tok}"
for n in [1985, 1986, 1987]:
    url = f"https://api.github.com/repos/SimpleSoftwareOrg/ai_rules_dart/issues/{n}"
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=20) as r:
        d = json.loads(r.read().decode("utf-8"))
    print(f"=== #{n} [{d['state']}] {d['title']} ===")
    print((d.get("body") or "")[:3000])
    print()
PY
