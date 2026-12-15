"""runc.py FILE.json: runs one saved command; fails loudly."""
import json, os, subprocess, sys
c = json.load(open(sys.argv[1])); env = dict(os.environ); env.update(c["env"])
r = subprocess.run(c["argv"], cwd=c["cwd"], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
if r.returncode: sys.stdout.write(r.stdout.decode(errors="replace")[-6000:]); sys.exit(r.returncode)
