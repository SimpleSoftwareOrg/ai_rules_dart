import random, re, sys
# api.py WS [NAME]: leaf API edit: (re)names one public function of the bottom library l0/p0_0 (new outline, new names)
f = sys.argv[1] + "/l0/p0_0/lib/x.dart"; v = sys.argv[2] if len(sys.argv) > 2 else str(random.randrange(10**9))
s = open(f).read(); line = f"int api{v}() => 1;\n"
s = re.sub(r"int api\d+\(\) => 1;\n", line, s) if re.search(r"int api\d+\(\)", s) else s + line
open(f, "w").write(s)
