#!/usr/bin/env bash
# L2, third agent: mod20 in the order of run 49466718424 (aquery of //... first, same server), and which file of
#   //bin:kernel differs between asp and aspmod (run 49492655895 found one of ten).
# mod20b: run 49466718424 counted, with aquery --output=summary, 431 actions under //bin:kernel for #835's fix (aspmod)
#   against 391 for asp; aquery jsonproto (49484841633) lists 391 in both. Here, in both arms: summary and text output of
#   deps(//bin:kernel) (text: each DartKernel/DartOutlineStable with its output and aspect path), and a cold build of
#   //bin:kernel with the process counts: does the binary-only graph run 20 more compiles, or list shared actions twice?
# fopt: as before, but every options edit is new (a numbered comment), so no cache answers a round: 8 alternating
#   rounds of a root lint-rule edit, links (main + #783) vs links + fopt; tests of the format runner and the
#   analyze/format code with the fixed patch (no caught Error); foptclean: the clean lint, 4 alternating rounds.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; AQ="$HEAD/.optlab/aq.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  arm asp asp; arm aspmod aspmod
  local a
  for a in asp aspmod; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-$a/rules_dart" --layers 5 --files 2 --tests 20 --bin; done
  python3 -m py_compile "$F" "$AQ" "$HEAD/.optlab/edits.py"
}
mod20b() {  # the old order (//... first, same server), then the programs by name
  local a t
  for a in asp aspmod; do
    cd "$W/$a"
    for t in //... //bin:kernel; do
      B aquery --noshow_progress --output=summary "deps($t)" > "$OUT/aqs-$a.txt" 2> "$OUT/aq-$a.err" || { tail -60 "$OUT/aq-$a.err"; exit 1; }
      say "$a summary of deps($t) after //... in the same server: $(pick -m1 -E '^[0-9]+ total actions' "$OUT/aqs-$a.txt"); $(pick -E '^ *(DartKernel|DartOutlineStable): ' "$OUT/aqs-$a.txt" | tr -s ' \n' ' ')"
    done
    B aquery --noshow_progress --output=text --include_commandline=false "mnemonic('DartKernel', deps(//bin:kernel))" > "$OUT/aqt-$a.txt" 2>> "$OUT/aq-$a.err" || true
    python3 - "$OUT/aqt-$a.txt" "$a" <<'PY' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, re, sys
txt = open(sys.argv[1]).read(); blocks = [b for b in re.split(r"\n(?=action ')", txt) if b.startswith("action '")]
conf = collections.Counter(); outs = collections.Counter()
for b in blocks:
    c = re.search(r"Configuration: (\S+)", b); o = re.search(r"Outputs: \[([^\],]*)", b)
    conf[c.group(1) if c else "?"] += 1; outs[o.group(1) if o else "?"] += 1
print(f"{sys.argv[2]}: {len(blocks)} DartKernel after //..., by configuration {dict(conf)}; outputs listed twice: {sum(1 for v in outs.values() if v > 1)}")
for b in blocks:
    if "da881aa0" in b or "/l0/p0_0/" in b: print("  " + " | ".join(l.strip() for l in b.splitlines() if re.match(r"\s*(Target|Configuration|AspectDescriptors|Outputs):", l))[:400]); break
PY
    B build --noshow_progress //bin:kernel > "$OUT/build-$a.txt" 2>&1 || { tail -60 "$OUT/build-$a.txt"; exit 1; }
    (cd bazel-bin/bin && find -L . -maxdepth 1 -type f -name 'kernel*' | sort | xargs -r sha256sum | cut -c1-16,65-) > "$OUT/prog-$a.txt" || true
    B shutdown
  done
  say "programs of //bin:kernel: $(paste -d' ' "$OUT/prog-asp.txt" "$OUT/prog-aspmod.txt" | awk '$1 != $3 {print "differ: " $2} $1 == $3 {n++} END {print n " same"}' | tr '\n' ' ')"
  paste "$OUT/prog-asp.txt" "$OUT/prog-aspmod.txt" | head -12
}
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
seed() {  # links' tools into a cache; fopt and o2fopt (one format tool) start from a copy and add theirs
  (cd "$W/links"; B build --noshow_progress -k --disk_cache="$W/links.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-links.txt" 2>&1 || { tail -100 "$OUT/seed-links.txt"; exit 1; }
   pick processes "$OUT/seed-links.txt" | tail -1; B clean 2> /dev/null; B shutdown)
  cp -r "$W/links.cache" "$W/fopt.cache"
  (cd "$W/fopt"; B build --noshow_progress -k --disk_cache="$W/fopt.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-fopt.txt" 2>&1 || { tail -100 "$OUT/seed-fopt.txt"; exit 1; }
   pick processes "$OUT/seed-fopt.txt" | tail -1; B clean 2> /dev/null; B shutdown)
  }
fopt() {
  fresh links; fresh fopt
  FLAGS="--disk_cache={ws}.run" GROUPS_=+dart_analyze,+dart_format BUDGET=420 python3 "$F" options-rule-300 options-edit 8 links="$W/links" fopt="$W/fopt"
  local a
  for a in links fopt; do (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -path '*.stage/*' ! -name '*.params' ! -name '*.sh' ! -path '*.format_options/*' | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"; done
  say "outputs after the last options edit: links $(wc -l < "$OUT/outputs-links.txt") files, fopt $(wc -l < "$OUT/outputs-fopt.txt"), $(diff "$OUT/outputs-links.txt" "$OUT/outputs-fopt.txt" | grep -c '^[<>]' || true) lines differ"
  diff "$OUT/outputs-links.txt" "$OUT/outputs-fopt.txt" | head -6 || true
  say "fopt's stand-in of the root options: $(cat "$W/fopt"/bazel-bin/analysis_config.format_options/analysis_options.yaml 2> /dev/null | tr -d '\n ' | cut -c1-200)"
}
foptclean() {  # what the stand-ins cost a clean lint: one DartFormatOptions per config, a format layout per target
  FLAGS="--disk_cache={ws}.run" GROUPS_=+dart_analyze,+dart_format BUDGET=300 python3 "$F" clean-300 clean 4 links="$W/links" fopt="$W/fopt"
}
fcheck() {  # the formatter's settings still reach the check: page_width 20 fails it in both arms, as many targets
  local a n
  for a in links fopt; do
    cd "$W/$a"; cp analysis_options.yaml "$RUNNER_TEMP/opts-$a"
    printf 'formatter:\n  page_width: 20\n' >> analysis_options.yaml
    B build --noshow_progress -k --disk_cache="$W/$a.run" "${X[@]}" //... > "$OUT/fcheck-$a.txt" 2>&1 && say "fcheck $a: build PASSED (wrong)" || say "fcheck $a: build failed as it should"
    n=$(pick -c "Checking Dart formatting" "$OUT/fcheck-$a.txt"); say "fcheck $a: $n lines naming a failed format check; $(pick -m1 -E 'would change|changed|Formatted' "$OUT/fcheck-$a.txt" | cut -c1-200)"
    cp "$RUNNER_TEMP/opts-$a" analysis_options.yaml; B shutdown
  done
}
o2fopt() {  # with #847: a package's and the root's lint rule edits
  cd "$W/o2fopt"; fresh o2fopt
  B build --noshow_progress -k --disk_cache="$W/o2fopt.run" "${X[@]}" //... > "$OUT/o2fopt-lint.txt" 2>&1 || { tail -100 "$OUT/o2fopt-lint.txt"; exit 1; }
  pick processes "$OUT/o2fopt-lint.txt" | tail -1
  FLAGS="--disk_cache=$W/o2fopt.run ${X[*]}" python3 "$HEAD/.optlab/edits.py" "$W/o2fopt" o2fopt-edits noop pkg_lint_rule options_comment
  B shutdown
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-fopt/rules_dart"
  local t; t=$(bazel query --noshow_progress "attr(name, 'analy|format|layout|options', tests(//dart/tests/...)) except attr(tags, manual, tests(//dart/tests/...))" 2> "$OUT/tests-query.err" | tr '\n' ' ') || { tail -30 "$OUT/tests-query.err"; exit 1; }
  say "tests: $(echo "$t" | wc -w) targets of //dart/tests and the format runner's"
  timeout 600 bazel test --noshow_progress --keep_going --test_output=errors //dart/private/tools:format_runner_test $t > "$OUT/tests.log" 2>&1 || say "tests exit $?"
  pick -E '^(//|ERROR|Executed)' "$OUT/tests.log" | pick -vE ' PASSED in ' | cut -c1-300 | head -40 | tee -a "$GITHUB_STEP_SUMMARY"
  bazel shutdown
}
smoke setup
section mod20b mod20b smoke
finish
