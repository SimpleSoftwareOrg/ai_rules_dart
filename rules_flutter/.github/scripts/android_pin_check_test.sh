#!/usr/bin/env bash
# Tests of android_pin_check.sh. Offline: the command is a fake script that fails with a fixture until its Nth call.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
w="$here/android_pin_check.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
export PIN_CHECK_SLEEP=0 CNT="$tmp/count"
cat >"$tmp/fx_gradle.txt" <<'EOF'
> Could not GET 'https://dl.google.com/x.pom'. Received status code 503 from server: Service Unavailable
android_pin: Gradle failed (exit 1); the pin file was not changed
EOF
cat >"$tmp/fx_wrapper.txt" <<'EOF'
Exception in thread "main" java.io.IOException: Downloading from https://services.gradle.org/distributions/gradle-8.14-all.zip failed: timeout (10000ms)
EOF
cat >"$tmp/fx_plugin.txt" <<'EOF'
- Plugin Repositories (could not resolve plugin artifact 'com.android.application:com.android.application.gradle.plugin:8.11.1')
EOF
cat >"$tmp/fx_missing.txt" <<'EOF'
  - Could not find com.example:gone:1.0.
android_pin: Gradle failed (exit 1); the pin file was not changed
EOF
cat >"$tmp/cmd.sh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$CNT" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$CNT"
if [ "$n" -le "$FAILS" ]; then cat "$FIXTURE" >&2; exit 3; fi
echo "$PIN" >android_model.json
EOF
chmod +x "$tmp/cmd.sh"
cd "$tmp" && git init -q . && echo pin >android_model.json && git add android_model.json || exit 1
export PIN=pin
run() { # name fixture failing-attempts expected-status expected-calls expected-network-errors
    rm -f "$CNT"
    FIXTURE="$tmp/$2" FAILS="$3" timeout 60 bash "$w" "$tmp/cmd.sh" >"$tmp/out" 2>&1; rc=$?
    check "$1: status" "$4" "$rc"; check "$1: calls" "$5" "$(cat "$CNT")"
    check "$1: network errors" "$6" "$(grep -c '^::error::network error, not a wrong pin' "$tmp/out")"
}
run "success"                              fx_missing.txt 0 0 1 0
run "one failed download runs again"       fx_gradle.txt  1 0 2 0
run "the wrapper's download runs again"    fx_wrapper.txt 2 0 3 0
run "a plugin's download runs again"       fx_plugin.txt  1 0 2 0
run "downloads that keep failing say so"   fx_gradle.txt  9 3 3 1
run "a missing artifact fails at once"     fx_missing.txt 9 3 1 0
PIN=other run "a wrong pin fails at once"  fx_gradle.txt  0 1 1 0
check "a wrong pin is named" 1 "$(grep -c '^::error::wrong pin' "$tmp/out")"
PIN=other run "a wrong pin after a download that failed" fx_gradle.txt 1 1 2 0
bash "$w" >/dev/null 2>&1; check "no command: status" 2 "$?"
[ "$fail" -eq 0 ] && echo "ANDROID PIN CHECK TESTS OK"
exit "$fail"
