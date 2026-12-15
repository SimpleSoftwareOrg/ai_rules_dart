"""A body edit a user would make: one statement more at the top of the first top-level function body of a Dart file.
  edit.py pick WSDIR LABELS_FILE   prints the workspace-relative path of the file to edit (lib/ first, then other sources, tests last)
  edit.py apply FILE TAG           inserts `  assert(1 > 0, 'TAG');` after the first top-level `...) {` line; exit 2 if there is none
The statement is formatted as dart format leaves it, so the format check and analysis of the e2e workspaces stay green."""
import os, re, sys

DECL = re.compile(r"^(?!class |abstract |extension |mixin |enum |if |for |while |switch |sealed |base |final class |interface )[A-Za-z_][^;=]*\)\s*(async\*?|sync\*)?\s*\{\s*$")


def first_decl(path):
    try:
        lines = open(path, encoding="utf-8").read().split("\n")
    except (OSError, UnicodeDecodeError):
        return None, None
    for i, l in enumerate(lines):
        if DECL.match(l):
            return lines, i
    return lines, None


if sys.argv[1] == "pick":
    ws, labels = sys.argv[2], sys.argv[3]
    files = []
    for l in open(labels):
        l = l.strip()
        if not l.startswith("//") or not l.endswith(".dart"):
            continue
        pkg, name = l[2:].split(":", 1)
        files.append(os.path.join(pkg, name) if pkg else name)

    def rank(f):
        t = 2 if re.search(r"(^|/)test(/|_)|_test\.dart$", f) else (0 if re.search(r"(^|/)lib/", f) else 1)
        return (t, f.count("/"), f)

    for f in sorted(set(files), key=rank):
        _, i = first_decl(os.path.join(ws, f))
        if i is not None:
            print(f)
            sys.exit(0)
    sys.exit(2)

path, tag = sys.argv[2], sys.argv[3]
lines, i = first_decl(path)
if i is None:
    sys.exit(2)
lines.insert(i + 1, "  assert(1 > 0, '%s');" % tag)
open(path, "w", encoding="utf-8").write("\n".join(lines))
print("%s:%d" % (path, i + 2))
