#!/usr/bin/env python3
"""mkcfg.py REPO: a package_config.json for the module-compiler sources repository (its BUILD's `packages` dict)."""
import json, re, sys
repo = sys.argv[1]; b = open(f"{repo}/BUILD.bazel").read()
d = dict(re.findall(r'"([A-Za-z_0-9]+)": "([^"|]+)\|([0-9.]+)"', b.split("packages =", 1)[1].split("}", 1)[0] + "}") and
         [(k, (p, v)) for k, p, v in re.findall(r'"([A-Za-z_0-9]+)": "([^"|]+)\|([0-9.]+)"', b.split("packages =", 1)[1].split("}", 1)[0])])
print(json.dumps({"configVersion": 2, "packages": [{"name": k, "rootUri": f"file://{repo}/{p}", "packageUri": "lib/", "languageVersion": v} for k, (p, v) in d.items()]}, indent=1))
