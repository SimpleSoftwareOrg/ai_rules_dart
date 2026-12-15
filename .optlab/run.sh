#!/usr/bin/env bash
# L7 aab-play: the release app bundle for the Play Store, e2e/android_template (the app of `flutter create`), Flutter 3.50.1:
# Bazel `-c opt //:android_release_bundle` against stock `flutter build appbundle --release`, both warm, after the same Dart
# edit (a string in lib/main.dart), alternating A B B A: wall time, and by phase (Bazel: profile per mnemonic and its critical
# path; stock: every Gradle task's time from an init script's build service, the rest is the flutter tool). Then what the two
# AABs hold by part, and what Play would serve per device (bundletool get-size total, by ABI).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; T="$RUNNER_TEMP"
source "$L/setup.sh"
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1000
W="$BASE/rules_flutter/e2e/android_template"; S="$T/stock/android_template"; F="$T/flutter"; GT=/tmp/gradle-tasks.tsv
export PATH="$F/bin:$PATH"
ROUNDS=6

check() {
  for f in zipcmp prof; do python3 -m py_compile "$L/$f.py"; done
  grep -q "You have pushed the button this many times:" "$W/lib/main.dart"
  mkdir -p ~/.gradle/init.d; cat > ~/.gradle/init.d/lab-timing.gradle <<'G'
// Every task's time and outcome, through the build-events API (works without and with the configuration cache).
import org.gradle.tooling.events.FinishEvent
import org.gradle.tooling.events.OperationCompletionListener
import org.gradle.tooling.events.task.TaskFinishEvent
import org.gradle.tooling.events.task.TaskSuccessResult
abstract class LabTaskTimer implements org.gradle.api.services.BuildService<org.gradle.api.services.BuildServiceParameters.None>, OperationCompletionListener {
  void onFinish(FinishEvent e) {
    if (!(e instanceof TaskFinishEvent)) return
    def r = e.result
    def how = r instanceof TaskSuccessResult ? (r.upToDate ? 'UP-TO-DATE' : (r.fromCache ? 'FROM-CACHE' : 'RAN')) : r.getClass().simpleName
    new File('/tmp/gradle-tasks.tsv') << "${e.descriptor.taskPath}\t${(r.endTime - r.startTime) / 1000.0}\t${how}\n"
  }
}
if (gradle.parent == null) {
  def labTimer = gradle.sharedServices.registerIfAbsent('labTaskTimer', LabTaskTimer) {}
  gradle.services.get(org.gradle.build.event.BuildEventsListenerRegistry).onTaskCompletion(labTimer)
}
G
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; echo "Flutter: $((SECONDS - t)) s"
  mkdir -p "$(dirname "$S")"; cp -r "$W" "$S"; rm -rf "$S"/bazel-* "$S/.bazelrc.user"
  curl -fsSL -o "$T/bundletool.jar" https://github.com/google/bundletool/releases/download/1.18.1/bundletool-all-1.18.1.jar; ls -l "$T/bundletool.jar"
  cd "$S"; : > $GT; t=$SECONDS; last 4 flutter build appbundle --release; echo "stock first appbundle (downloads): $((SECONDS - t)) s"
  sort -t$'\t' -k2 -n -r $GT | head -15
  cd "$W"; t=$SECONDS; last 3 bazel build -c opt //:android_release_bundle; echo "bazel first -c opt //:android_release_bundle (fetches): $((SECONDS - t)) s"
}
rounds() {
  local i side d t0 t1 dt
  for i in $(seq 1 $ROUNDS); do
    if [ $((i % 2)) = 1 ]; then order="bazel stock"; else order="stock bazel"; fi
    for side in $order; do
      if [ "$side" = bazel ]; then d="$W"; else d="$S"; fi
      sed -i "s|You have pushed the button[^']*:|You have pushed the button (edit $i) times:|" "$d/lib/main.dart"
      grep -c "(edit $i)" "$d/lib/main.dart" > /dev/null
      t0=$(date +%s.%N)
      if [ "$side" = bazel ]; then
        (cd "$d" && bazel build -c opt --profile="$O/bazel-edit$i.json.gz" //:android_release_bundle > /tmp/b.log 2>&1) || { tail -50 /tmp/b.log; return 1; }
      else
        : > $GT; (cd "$d" && flutter build appbundle --release > /tmp/s.log 2>&1) || { tail -50 /tmp/s.log; return 1; }; cp $GT "$O/stock-edit$i.tsv"
      fi
      t1=$(date +%s.%N); dt=$(python3 -c "print(f'{$t1-$t0:.2f}')")
      echo "round $i $side: $dt s"; echo "$side $i $dt" >> "$O/rounds.txt"
    done
  done
  python3 - "$O" $ROUNDS <<'P'
import sys, statistics as st, collections, math
o, n = sys.argv[1], int(sys.argv[2])
t = collections.defaultdict(dict)
for l in open(o + "/rounds.txt"): s, i, d = l.split(); t[s][int(i)] = float(d)
b, s = [t["bazel"][i] for i in range(1, n + 1)], [t["stock"][i] for i in range(1, n + 1)]
w = sum(x < y for x, y in zip(b, s)); e = max(w, n - w); p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
print(f"| side | median s | min..max | \n|---|---|---|\n| bazel | {st.median(b):.2f} | {min(b):.2f}..{max(b):.2f} |\n| stock | {st.median(s):.2f} | {min(s):.2f}..{max(s):.2f} |")
print(f"bazel faster in {w}/{n} rounds, sign test p {p:.3f}")
# Stock by Gradle task: median seconds over the rounds, tasks that ran.
g = collections.defaultdict(list); how = collections.defaultdict(collections.Counter); tot = []
for i in range(1, n + 1):
    s1 = 0
    for l in open(f"{o}/stock-edit{i}.tsv"):
        p_, d, h = l.rstrip("\n").split("\t"); g[p_].append(float(d)); how[p_][h] += 1; s1 += float(d)
    tot.append(s1)
print(f"\nstock: Gradle task time summed per round, median {st.median(tot):.2f} s; tasks over 0.05 s (median s, outcome):")
for p_, v in sorted(g.items(), key=lambda x: -st.median(x[1])):
    if st.median(v) >= 0.05: print(f"- {p_}: {st.median(v):.2f} {dict(how[p_])}")
P
  for i in 2 5; do python3 "$L/prof.py" "$O/bazel-edit$i.json.gz" --top 20; done
  cd "$W"; bazel shutdown
}
sizes() {
  cp -L "$W/bazel-bin/android_release_bundle.aab" "$O/bazel.aab"; cp "$S/build/app/outputs/bundle/release/app-release.aab" "$O/stock.aab"
  python3 "$L/zipcmp.py" "bazel=$O/bazel.aab" "stock=$O/stock.aab"
  local f
  for f in bazel stock; do
    last 3 java -jar "$T/bundletool.jar" build-apks --bundle="$O/$f.aab" --output="$T/$f.apks" --overwrite
    echo "#### $f: what Play serves (bytes, by ABI)"; java -jar "$T/bundletool.jar" get-size total --apks="$T/$f.apks" --dimensions=ABI,SDK
    unzip -l "$T/$f.apks" | tail -1
  done
}

smoke check
section setup setup
section rounds rounds setup
section sizes sizes setup
finish
