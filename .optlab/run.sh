#!/usr/bin/env bash
# The pub archive scanner: the same verdicts from a decoder with typed buffers and an inner loop.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
DL="$BASE/rules_dart/e2e/build_runner/pubspec.lock"; FL="$BASE/rules_flutter/e2e/android_plugins/pubspec.lock"
mk_dart "$SCR/a" "$BASE" "$DL"; mk_dart "$SCR/b" "$HEAD" "$DL"; mk_flutter "$SCR/f" "$BASE" "$FL"
for v in a b f; do (cd "$SCR/$v" && bazel query 'labels(actual, @h0//:all)' >/dev/null); done
OA=$(ob "$SCR/a"); OB=$(ob "$SCR/b")
apart "$SCR/a" "$SCR/b"
sc() { ls "$1"/external/*dart_pub_scanner/scanner; }
SA=$(sc "$OA"); SB=$(sc "$OB"); RT=$(ls "$OA"/external/*dart+dart_linux-x64/bin/dartaotruntime)
cmp -s "$SA" "$SB" && { say "the two scanners are the same file"; exit 1; }
say "scanner size: A $(stat -c %s "$SA"), B $(stat -c %s "$SB") bytes"
mkdir -p "$SCR/arc"; python3 - "$RC" "$SCR/arc" "$DL" "$FL" <<'E'
import os,re,shutil,sys
rc,out=sys.argv[1:3]
for tag,l in zip(("dart","flutter"),sys.argv[3:]):
    t=open(l).read(); os.makedirs(f"{out}/{tag}",exist_ok=True)
    for n,body in re.findall(r"^  (\w+):\n((?:    .*\n)+)",t,re.M):
        m=re.search(r'sha256: "?([0-9a-f]{64})',body)
        if m and os.path.exists(f"{rc}/content_addressable/sha256/{m[1]}/file"): shutil.copy(f"{rc}/content_addressable/sha256/{m[1]}/file",f"{out}/{tag}/{n}.tgz")
E
for t in dart flutter; do say "$t lock: $(ls "$SCR/arc/$t" | wc -l) archives, $(du -sm "$SCR/arc/$t" | cut -f1) MB packed, $(cat "$SCR/arc/$t"/*.tgz | gzip -dc 2>/dev/null | wc -c) bytes unpacked"; done
for x in a:"$SA" b:"$SB"; do "$RT" "${x#*:}" "$SCR"/arc/*/*.tgz >"$SCR/real.${x%%:*}"; done
cmp "$SCR/real.a" "$SCR/real.b" && say "verdicts of $(wc -l <"$SCR/real.a") real archives: identical ($(grep -c '"ok":true' "$SCR/real.a") clean)"
python3 "$HEAD/.optlab/fuzz.py" "$SCR/fuzz" 12000 $(find "$SCR/arc" -name '*.tgz' -size -40k | sort)
for x in a:"$SA" b:"$SB"; do find "$SCR/fuzz" -type f | sort | xargs -n 400 "$RT" "${x#*:}" >"$SCR/fuzz.${x%%:*}"; done
cmp "$SCR/fuzz.a" "$SCR/fuzz.b" && say "verdicts of $(wc -l <"$SCR/fuzz.a") damaged or hostile archives: identical ($(grep -c '"ok":true' "$SCR/fuzz.a") clean, $(grep -c refusal "$SCR/fuzz.a") refused, $(grep -c unscannable "$SCR/fuzz.a") unscannable)"
for t in dart flutter; do
  python3 "$AB" --name "scan each $t archive in its own process" --pairs 10 \
    --a "for f in $SCR/arc/$t/*.tgz; do $RT $SA \$f; done" --b "for f in $SCR/arc/$t/*.tgz; do $RT $SB \$f; done"
done
python3 "$AB" --name "gzip -t of the same dart archives, for scale (A scanner B, B gzip)" --pairs 5 --a "$RT $SB $SCR/arc/dart/*.tgz" --b "for f in $SCR/arc/dart/*.tgz; do gzip -dc \$f >/dev/null || true; done"
big="$SCR/arc/dart/riverpod.tgz"
python3 "$AB" --name "scan riverpod" --pairs 10 --a "$RT $SA $big" --b "$RT $SB $big"
python3 "$AB" --name "scan one tiny archive (process start)" --pairs 20 --a "$RT $SA $(ls -S "$SCR"/arc/dart/*.tgz | tail -1)" --b "$RT $SB $(ls -S "$SCR"/arc/dart/*.tgz | tail -1)"
for x in A:"$SA" B:"$SB"; do say "peak memory on riverpod, ${x%%:*}: $(/usr/bin/time -f %M "$RT" "${x#*:}" "$big" 2>&1 >/dev/null) KB"; done
# The real flow: every package repository of the lock fetched again, at once, from cached archives.
cat >"$SCR/reset.sh" <<'E'
#!/usr/bin/env bash
set -euo pipefail
(cd "$1" && bazel shutdown); cd "$2/external"; chmod -R u+w *+h0__* 2>/dev/null || true; rm -rf *+h0__* @*+h0__*.marker
E
chmod +x "$SCR/reset.sh"
R=$(cd "$OA/external" && ls -d *+h0__* | sed 's/^/--repo=@@/' | xargs)
(cd "$OA/external" && ls -d *+h0__*) >"$OUT/spokes.txt"
for v in a b; do O=$OA; [ $v = b ] && O=$OB; "$SCR/reset.sh" "$SCR/$v" "$O"; (cd "$SCR/$v" && bazel fetch $R --profile="$OUT/refetch-$v.profile.gz"); done
python3 "$AB" --name "fetch the $(wc -l <"$OUT/spokes.txt") package repositories, archives cached" --pairs 8 --warmup 0 \
  --prep-a "$SCR/reset.sh $SCR/a $OA" --prep-b "$SCR/reset.sh $SCR/b $OB" --a "cd $SCR/a && bazel fetch $R" --b "cd $SCR/b && bazel fetch $R"
d=0; while read -r r; do diff -r "$OA/external/$r" "$OB/external/$r" >/dev/null || { d=$((d + 1)); say "differs: $r"; }; done <"$OUT/spokes.txt"; say "package repositories that differ: $d"
cd "$HEAD/rules_dart" && bazel test --lockfile_mode=off //dart/pub:pub_scan_test $(bazel query --lockfile_mode=off "filter('pub_archive_scan|pub_symlink', tests(//dart/...))" 2>/dev/null | xargs) --keep_going 2>&1 | tail -25 | tee -a "$GITHUB_STEP_SUMMARY"
