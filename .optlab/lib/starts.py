"""starts.py FILE A B: cold starts per variant (lines `TAG BLOCK TOTALTIME_MS NCDFE_LINES FLUTTERACTIVITY1_LINES`): n, median,
range, block medians, B-A, blocks where B < A, two-sided Mann-Whitney p (normal approximation, ties averaged), log lines."""
import collections, math, statistics, sys

rows = collections.defaultdict(list)
blocks = collections.defaultdict(lambda: collections.defaultdict(list))
logs = collections.defaultdict(lambda: [0, 0])
for line in open(sys.argv[1]):
    p = line.split()
    if len(p) < 5 or not p[2].isdigit():
        continue
    rows[p[0]].append(int(p[2])); blocks[p[0]][p[1]].append(int(p[2]))
    logs[p[0]][0] += int(p[3]); logs[p[0]][1] += int(p[4])
a, b = sys.argv[2], sys.argv[3]
for t in (a, b):
    v = rows[t]
    if not v:
        print(f"{t}: no samples"); continue
    bm = {k: statistics.median(x) for k, x in sorted(blocks[t].items())}
    print(f"{t}: n={len(v)} median={statistics.median(v)} ms (min {min(v)}, max {max(v)}); block medians {bm};"
          f" log lines over all starts: NoClassDefFoundError {logs[t][0]}, FlutterActivity$1 {logs[t][1]}; all={v}")
x, y = rows[a], rows[b]
if x and y:
    allv = sorted((v, i) for i, v in enumerate(x + y))
    ranks = [0.0] * len(allv); i = 0
    while i < len(allv):
        j = i
        while j + 1 < len(allv) and allv[j + 1][0] == allv[i][0]:
            j += 1
        for k in range(i, j + 1):
            ranks[allv[k][1]] = (i + j) / 2 + 1
        i = j + 1
    r1 = sum(ranks[:len(x)]); n1, n2 = len(x), len(y)
    u = r1 - n1 * (n1 + 1) / 2; mu = n1 * n2 / 2; sd = math.sqrt(n1 * n2 * (n1 + n2 + 1) / 12)
    z = (u - mu) / sd if sd else 0.0
    p = math.erfc(abs(z) / math.sqrt(2))
    common = sorted(set(blocks[a]) & set(blocks[b]))
    wins = sum(statistics.median(blocks[b][k]) < statistics.median(blocks[a][k]) for k in common)
    print(f"{b} - {a}: {statistics.median(y) - statistics.median(x):+.1f} ms median"
          f" ({100 * (statistics.median(y) / statistics.median(x) - 1):+.1f} %), {b} faster in {wins}/{len(common)} blocks,"
          f" Mann-Whitney U={u:.0f} p={p:.4f}")
