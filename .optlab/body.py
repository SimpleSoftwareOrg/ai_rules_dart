import random, re, sys
f = sys.argv[1] + "/l0/p0_0/lib/src/f1.dart"; v = sys.argv[2] if len(sys.argv) > 2 else str(random.randrange(10**9))
s = open(f).read(); open(f, "w").write(re.sub(r"x \+ \d+;", f"x + {v};", s))
