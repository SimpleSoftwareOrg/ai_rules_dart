#!/usr/bin/env bash
#
# Steps 2 and 3 of a release candidate (RELEASING.md, "Release candidate"), in one command:
#
#   release_candidate.sh --commit=<sha> --out=<dir> [--version=1.0.0] [--step=all|archives|apps]
#                        [--ref=main] [--apps=wonderous,zulip,devtools] [--accept=<issue>,...]
#                        [--wait-hours=10]
#
# archives (step 2). In a scratch clone of this checkout, with no remote it can push to: checks out
#   <sha> (a commit of origin/<ref>, from a checkout without changes), verifies neither release tag
#   exists there, tags rules_dart-v<version> at <sha> and runs release_prep.sh for it so
#   export-subst stamps <sha> rather than the floor commit; then raises the floor of rules_flutter on
#   ai_rules_dart to <version> with `floor set` and commits that (a fixed author and the date of
#   <sha>, so that a second run makes the same commit and the same archives), proves it with
#   `floor verify`, tags rules_flutter-v<version> there (tags of the clone only, never pushed) and
#   runs release_prep.sh for it. The rules_dart release that rules_flutter's floor names does not
#   exist yet: a curl shim serves the archive just made, and its digest, in its place. Writes
#   <dir>/archives/ (both archives, their docs archives and notes) and <dir>/candidate.txt: the
#   date, the commit, the floor commit, and the name, size and SHA-256 of each archive.
#
# apps (step 3). Checks that each app of --apps (<app> or <app>:<host>, comma-separated) has no
#   known failure at <sha> but those of the issues --accept names (limits of the release, named in
#   its docs and notes), that --ref is at <sha>, starts the real-app gate there
#   (`gh workflow run real-apps.yaml`, passing -f apps=... only when --apps differs from the
#   default), waits for its run on the branch real-apps-gate, downloads its reports and archives,
#   and fails unless every selected app built on every selected host with the status ok, or failed
#   only as an accepted known failure says, and the gate's archives are the candidate's:
#   the same SHA-256 when they have the same name, else (the gate makes its archives as a rehearsal,
#   v0.0.0, from <sha> itself) the same files but for those of the floor commit and the prebuilt
#   tools table. Appends the result to candidate.txt.
#
# Nothing of the apps runs here: the gate builds them on GitHub-hosted runners only. Needs git,
# bazel, jq, openssl, and for apps an authenticated gh (GH_REPO, default
# SimpleSoftwareOrg/ai_rules_dart). Run it in an up-to-date checkout: the notes start at the
# newest release whose tag the checkout has.
set -o errexit -o nounset -o pipefail

die() {
  echo "release_candidate: $*" >&2
  exit 1
}
note() { echo "release_candidate: $*" >&2; }

default_apps="wonderous,zulip,devtools"
commit="" out="" version="1.0.0" step="all" ref="main" apps="$default_apps"
wait_hours=10 accept=""
for arg in "$@"; do
  case "$arg" in
    --commit=*) commit="${arg#--commit=}" ;;
    --out=*) out="${arg#--out=}" ;;
    --version=*) version="${arg#--version=}" ;;
    --step=*) step="${arg#--step=}" ;;
    --ref=*) ref="${arg#--ref=}" ;;
    --apps=*) apps="${arg#--apps=}" ;;
    --accept=*) accept="${arg#--accept=}" ;;
    --wait-hours=*) wait_hours="${arg#--wait-hours=}" ;;
    *) die "unknown argument '$arg' (see the head of this script)" ;;
  esac
done
[ -n "$commit" ] || die "--commit=<sha> is required"
[ -n "$out" ] || die "--out=<dir> is required"
[ -n "$apps" ] || die "--apps cannot be empty"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version '$version' is not X.Y.Z"
[[ "$wait_hours" =~ ^[0-9]+$ ]] || die "--wait-hours '$wait_hours' is not a number"
[[ "$accept" =~ ^([0-9]+(,[0-9]+)*)?$ ]] || die "--accept takes issue numbers, as 667,430, not '$accept'"
# " 667 430 ": the issues whose known failures the candidate accepts.
accepted=" $(echo "$accept" | tr ',' ' ') "
case "$step" in all | archives | apps) ;; *) die "--step is all, archives or apps, not '$step'" ;; esac
REPO="${GH_REPO:-SimpleSoftwareOrg/ai_rules_dart}"
# Seconds between two questions to GitHub while the gate runs.
POLL="${RELEASE_CANDIDATE_POLL:-120}"

root="$(git rev-parse --show-toplevel)" || die "not inside a git checkout"
commit="$(git -C "$root" rev-parse --verify --quiet "${commit}^{commit}")" ||
  die "this checkout has no commit '$commit' (git fetch first)"
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
clone="$out/work/clone"
record="$out/candidate.txt"
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
sha_hex() { openssl dgst -sha256 "$1" | awk '{print $NF}'; }
size_of() { wc -c <"$1" | tr -d ' '; }

# The prebuilt tools table that release_prep.sh puts into each archive (empty here: the tools are
# built by the release's own `tools` job).
table_of() {
  case "$1" in
    rules_dart) echo dart/private/prebuilt_tools.json ;;
    rules_flutter) echo flutter/private/prebuilt_tools.json ;;
  esac
}

floor_tool() { (cd "$clone/rules_dart/tools" && bazel run --ui_event_filters=-info --noshow_progress \
  --show_result=0 //release:release -- "$@"); }

step_archives() {
  # As the apps step builds only what --ref has: the candidate is a commit of origin/<ref>, made
  # from a checkout with nothing of its own.
  [ -z "$(git -C "$root" status --porcelain)" ] ||
    die "the checkout $root has uncommitted or untracked files: make the candidate from a clean one"
  git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$ref" >/dev/null ||
    die "the checkout has no origin/$ref (git fetch origin $ref)"
  git -C "$root" merge-base --is-ancestor "$commit" "refs/remotes/origin/$ref" ||
    die "$commit is not on origin/$ref (git fetch origin $ref, or choose a commit of $ref)"
  [ ! -e "$out/archives" ] && [ ! -e "$out/work" ] || die "$out already holds a candidate: give an empty --out"
  mkdir -p "$out/archives" "$out/work/bin" "$out/work/serve"
  # Shut down the Bazel servers of the clone, also after a failure.
  trap '[ -d "$clone/rules_dart/tools" ] && (cd "$clone/rules_dart/tools" && bazel shutdown) >/dev/null 2>&1 || true' EXIT

  note "scratch clone of $root at $commit"
  git clone --quiet --no-hardlinks --no-checkout "$root" "$clone"
  g() { git -C "$clone" "$@"; }
  # The commit may be on no branch of the checkout (origin/main only), which a clone does not copy.
  g cat-file -e "${commit}^{commit}" 2>/dev/null || g fetch --quiet "$root" "$commit"
  g checkout --quiet --detach "$commit"
  g remote remove origin
  g remote add origin .
  g config remote.origin.pushurl DISABLED
  local m
  for m in rules_dart rules_flutter; do
    ! g rev-parse --verify --quiet "refs/tags/$m-v$version" >/dev/null ||
      die "the tag $m-v$version exists: $version is released already, or the checkout has a stray tag"
  done

  local date floor_commit="" dart_archive="rules_dart-v$version.tar.gz"
  date="$(g show -s --format=%cI "$commit")"

  # Tag and archive rules_dart at $commit (before the floor commit) so .gitattributes export-subst
  # stamps $commit rather than the floor commit, matching both real releases and the gate's archives.
  GIT_COMMITTER_DATE="$date" g -c user.name=release-candidate -c user.email=release-candidate@invalid \
    -c tag.gpgSign=false tag -a "rules_dart-v$version" -m "release candidate $version, never pushed"
  note "release_prep.sh rules_dart-v$version"
  (cd "$clone" && RELEASE_OUT="$out/archives" bash .github/workflows/release_prep.sh "rules_dart-v$version") \
    >"$out/archives/rules_dart-v$version.notes.txt" || die "release_prep.sh rules_dart-v$version failed"
  [ -f "$out/archives/$dart_archive" ] || die "release_prep.sh wrote no $dart_archive"

  local dart_integrity="sha256-$(openssl dgst -sha256 -binary "$out/archives/$dart_archive" | openssl base64 -A)"
  floor_tool floor set "$version" --integrity="$dart_integrity" --root="$clone" >&2 ||
    die "floor set $version failed"
  if [ -n "$(g status --porcelain)" ]; then
    g add -A
    GIT_AUTHOR_DATE="$date" GIT_COMMITTER_DATE="$date" g -c user.name=release-candidate \
      -c user.email=release-candidate@invalid -c commit.gpgsign=false commit --quiet --no-verify -m \
      "chore(flutter): require ai_rules_dart $version

rules_flutter takes the floor of its ai_rules_dart dependency to $version, for the release
candidate (RELEASING.md). Made in a scratch clone and never pushed.

Changelog: Requires \`ai_rules_dart\` $version or newer"
    floor_tool floor verify --base="$commit" --head=HEAD "$version" --integrity="$dart_integrity" --root="$clone" >&2 ||
      die "floor verify: the floor commit is not exactly \`floor set $version\`"
    floor_commit="$(g rev-parse HEAD)"
    g diff --name-only "$commit" "$floor_commit" >"$out/work/floor.files"
  else
    note "the floor of rules_flutter is $version at $commit already"
    : >"$out/work/floor.files"
  fi
  GIT_COMMITTER_DATE="$date" g -c user.name=release-candidate -c user.email=release-candidate@invalid \
    -c tag.gpgSign=false tag -a "rules_flutter-v$version" -m "release candidate $version, never pushed"

  # The curl shim: the download of the rules_dart release at the floor, and the GitHub API's answer
  # about it, come from the archive just made. Every other request goes to the real curl.
  cp "$out/archives/$dart_archive" "$out/work/serve/$dart_archive"
  jq -n --arg name "$dart_archive" --arg digest "sha256:$(sha_hex "$out/archives/$dart_archive")" \
    '{tag_name: ("rules_dart-v" + ($name | ltrimstr("rules_dart-v") | rtrimstr(".tar.gz"))),
      draft: false, assets: [{name: $name, digest: $digest}]}' >"$out/work/serve/release.json"
  local real_curl
  real_curl="$(command -v curl)" || die "no curl on PATH"
  cat >"$out/work/bin/curl" <<SHIM
#!/usr/bin/env bash
# Written by release_candidate.sh: serves the release candidate's rules_dart-v$version.
set -o errexit -o nounset -o pipefail
serve='$out/work/serve'
file="" output="" writeout="" headers="" prev=""
for a in "\$@"; do
  case "\$prev" in
    --output | -o) output="\$a" ;;
    --write-out | -w) writeout="\$a" ;;
    --dump-header | -D) headers="\$a" ;;
  esac
  case "\$a" in
    https://github.com/*/releases/download/rules_dart-v$version/$dart_archive) file="\$serve/$dart_archive" ;;
    https://api.github.com/repos/*/releases/tags/rules_dart-v$version) file="\$serve/release.json" ;;
  esac
  prev="\$a"
done
[ -n "\$file" ] || exec '$real_curl' "\$@"
[ -z "\$headers" ] || : >"\$headers"
if [ -n "\$output" ]; then cp "\$file" "\$output"; else cat "\$file"; fi
[ -z "\$writeout" ] || printf 200
SHIM
  chmod +x "$out/work/bin/curl"
  note "release_prep.sh rules_flutter-v$version"
  (cd "$clone" && PATH="$out/work/bin:$PATH" RELEASE_OUT="$out/archives" \
    bash .github/workflows/release_prep.sh "rules_flutter-v$version") \
    >"$out/archives/rules_flutter-v$version.notes.txt" || die "release_prep.sh rules_flutter-v$version failed"

  {
    echo "release candidate $version, archives made $(now)"
    echo "commit $commit"
    if [ -n "$floor_commit" ]; then
      echo "floor commit $floor_commit (chore(flutter): require ai_rules_dart $version, not pushed)"
    else
      echo "floor commit none (the floor is $version at the commit)"
    fi
    for m in rules_dart rules_flutter; do
      local f="$out/archives/$m-v$version.tar.gz"
      [ -f "$f" ] || die "release_prep.sh wrote no $(basename "$f")"
      echo "archive $(basename "$f") $(size_of "$f") bytes sha256 $(sha_hex "$f")"
    done
  } >"$record"
  cat "$record"
}

# Prints "<path><tab><sha256>" for each file under $1, and "<path><tab>link <target>" for each link,
# sorted.
tree_list() {
  (cd "$1" && find . \( -type f -o -type l \) | while IFS= read -r f; do
    if [ -L "$f" ]; then printf '%s\tlink %s\n' "$f" "$(readlink "$f")"; else printf '%s\t%s\n' "$f" "$(sha_hex "$f")"; fi
  done) | LC_ALL=C sort
}

# Compares the gate's archive $2 of module $1 with the candidate's $3. Prints the problems.
compare_archive() {
  local m="$1" gate="$2" cand="$3" a b
  if [ "$(basename "$gate")" = "$(basename "$cand")" ]; then
    [ "$(sha_hex "$gate")" = "$(sha_hex "$cand")" ] ||
      echo "$m: the gate's $(basename "$gate") has sha256 $(sha_hex "$gate"), the candidate's $(sha_hex "$cand")"
    return 0
  fi
  a="$out/work/compare/$m/candidate"
  b="$out/work/compare/$m/gate"
  rm -rf "$out/work/compare/$m"
  mkdir -p "$a" "$b"
  tar -xzf "$cand" -C "$a"
  tar -xzf "$gate" -C "$b"
  # Each holds one directory, <module>-<version>/.
  a="$(find "$a" -mindepth 1 -maxdepth 1)"
  b="$(find "$b" -mindepth 1 -maxdepth 1)"
  local allowed="$out/work/compare/$m/allowed"
  {
    echo "./$(table_of "$m")"
    sed -n "s|^$m/|./|p" "$out/work/floor.files"
  } | LC_ALL=C sort -u >"$allowed"
  tree_list "$a" >"$out/work/compare/$m/candidate.list"
  tree_list "$b" >"$out/work/compare/$m/gate.list"
  LC_ALL=C comm -3 "$out/work/compare/$m/candidate.list" "$out/work/compare/$m/gate.list" |
    sed 's/^	//' | cut -f1 | LC_ALL=C sort -u |
    LC_ALL=C comm -23 - "$allowed" | while IFS= read -r f; do
      echo "$m: ${f#./} differs between the gate's $(basename "$gate") and $(basename "$cand"), beyond the floor change"
    done
}

step_apps() {
  [ -f "$record" ] && [ -f "$out/work/floor.files" ] || die "$out has no archives: run --step=archives first"
  local spec app only_host app_hosts selected_hosts host yaml problems="$out/work/problems"
  local targets="" seen_apps=" " seen_targets=" "
  local -a specs
  : >"$problems"
  case "$apps" in ,* | *, | *,,*) die "--apps has an empty entry in '$apps'" ;; esac
  IFS=',' read -r -a specs <<<"$apps"
  [ "${#specs[@]}" -gt 0 ] || die "--apps cannot be empty"
  for spec in "${specs[@]}"; do
    [ -n "$spec" ] || die "--apps has an empty entry in '$apps'"
    case "$spec" in
      *:*)
        app="${spec%%:*}"
        only_host="${spec#*:}"
        [ -n "$app" ] && [ -n "$only_host" ] && [[ "$only_host" != *:* ]] ||
          die "--apps entry '$spec' is not <app> or <app>:<host>"
        ;;
      *)
        app="$spec"
        only_host=""
        ;;
    esac
    yaml="$(git -C "$root" show "$commit:real_apps/$app/app.yaml" 2>/dev/null)" ||
      die "there is no real_apps/$app/app.yaml at $commit"
    app_hosts="$(sed -n 's/^hosts: *\[\(.*\)\] *$/\1/p' <<<"$yaml" | tr -d ' ' | tr ',' ' ')"
    [ -n "${app_hosts// /}" ] || die "real_apps/$app/app.yaml names no hosts"
    if [ -n "$only_host" ]; then
      case " $app_hosts " in
        *" $only_host "*) ;;
        *) die "real_apps/$app/app.yaml at $commit has no host '$only_host' (hosts: $app_hosts)" ;;
      esac
      selected_hosts="$only_host"
    else
      selected_hosts="$app_hosts"
    fi
    case "$seen_apps" in
      *" $app "*) ;;
      *)
        seen_apps="$seen_apps$app "
        if ! grep -qx 'known_failures: \[\]' <<<"$yaml"; then
          # Each entry names its issue on a line `issue: <url>/issues/<n>`.
          local entries issues n bad=""
          entries="$(grep -c '^ *- command:' <<<"$yaml" || true)"
          issues="$(sed -n 's|^ *issue: *[^ ]*/issues/\([0-9][0-9]*\) *$|\1|p' <<<"$yaml")"
          [ "$(echo "$issues" | grep -c . || true)" = "$entries" ] ||
            die "real_apps/$app/app.yaml at $commit: cannot read the issue of each known failure"
          for n in $issues; do
            case "$accepted" in *" $n "*) ;; *) bad="$bad #$n" ;; esac
          done
          [ -z "$bad" ] ||
            die "real_apps/$app/app.yaml has known failures at $commit that --accept does not name:$bad"
        fi
        ;;
    esac
    for host in $selected_hosts; do
      case "$seen_targets" in
        *" $app:$host "*) ;;
        *)
          seen_targets="$seen_targets$app:$host "
          targets="$targets$app:$host "
          ;;
      esac
    done
  done
  grep -qx "commit $commit" "$record" || die "the archives in $out are of another commit: $(sed -n 's/^commit //p' "$record")"

  local head started run="" id
  head="$(gh api "repos/$REPO/commits/$ref" | jq -r .sha)" || die "cannot read $ref of $REPO"
  [ "$head" = "$commit" ] || die "$ref of $REPO is at $head, not $commit: the gate builds the head of $ref"
  started="$(now)"
  note "starting the real-app gate on $ref ($commit) at $started"
  if [ "$apps" != "$default_apps" ]; then
    gh workflow run real-apps.yaml --repo "$REPO" --ref "$ref" -f apps="$apps" >&2 ||
      die "gh workflow run real-apps.yaml failed"
  else
    gh workflow run real-apps.yaml --repo "$REPO" --ref "$ref" >&2 ||
      die "gh workflow run real-apps.yaml failed"
  fi
  local deadline=$(($(date +%s) + wait_hours * 3600))
  while :; do
    run="$(gh run list --repo "$REPO" --workflow real-apps.yaml --branch real-apps-gate --limit 20 \
      --json databaseId,headSha,createdAt,status,conclusion,url |
      jq -c --arg sha "$commit" --arg since "$started" \
        '[.[] | select(.headSha == $sha and .createdAt >= $since)] | sort_by(.createdAt) | .[0] // empty')"
    if [ -n "$run" ] && [ "$(jq -r .status <<<"$run")" = completed ]; then break; fi
    [ "$(date +%s)" -lt "$deadline" ] || die "no finished gate run on real-apps-gate at $commit after $wait_hours h"
    sleep "$POLL"
  done
  id="$(jq -r .databaseId <<<"$run")"
  note "gate run $(jq -r .url <<<"$run"): $(jq -r .conclusion <<<"$run")"
  rm -rf "$out/gate"
  mkdir -p "$out/gate/archives" "$out/gate/reports"
  gh run download "$id" --repo "$REPO" --name real-apps-archives --dir "$out/gate/archives" >&2 ||
    echo "the gate run has no archives (its archives job failed)" >>"$problems"
  gh run download "$id" --repo "$REPO" --pattern 'real-apps-report-*' --dir "$out/gate/reports" >&2 || true

  local target report status lines=""
  for target in $targets; do
    app="${target%%:*}"
    host="${target#*:}"
    report="$(find "$out/gate/reports" -name "$app-$host.json" | head -n 1)"
      if [ -z "$report" ]; then
        echo "$app on $host: no report (the gate has no such job, or it ended before writing one)" >>"$problems"
        continue
      fi
      status="$(jq -r '.status // "unreadable"' "$report" 2>/dev/null || echo unreadable)"
      if [ "$status" = known ]; then
        # Known failures of accepted issues only: a limit of the release, not a fault.
        # A report that says known but names no failure proves nothing: refused.
        local known
        known="$(jq -r '(.failures // [])[] | .known_issue // "none"' "$report" 2>/dev/null |
          sed 's|.*/issues/||' | sort -u | tr '\n' ' ')"
        if [ -z "${known// /}" ]; then
          status="known, but the report names no known failure"
        else
          status="known, accepted:"
          for n in $known; do
            case "$accepted" in *" $n "*) status="$status #$n" ;; *) status=known ;; esac
            [ "$status" != known ] || break
          done
        fi
      fi
      lines="$lines$app on $host: $status"$'\n'
      case "$status" in ok | "known, accepted:"*) ;; *)
        echo "$app on $host: $status" >>"$problems"
        jq -r '.failures[]? | "  \(.command // "before its commands") failed\(if .known_issue then " (known failure: \(.known_issue))" else "" end)"' \
          "$report" >>"$problems" 2>/dev/null || true
        ;;
      esac
    done

  local m gate cand
  for m in rules_dart rules_flutter; do
    cand="$out/archives/$m-v$version.tar.gz"
    gate="$(find "$out/gate/archives" -name "$m-v*.tar.gz" ! -name '*.docs.tar.gz' ! -name '*-tools-*' \
      ! -name '*-pub_scanner-*' ! -name '*-untracked_pack-*' ! -name '*-web_pack-*' | head -n 1)"
    if [ -z "$gate" ]; then
      [ -s "$problems" ] && grep -q "has no archives" "$problems" ||
        echo "$m: the gate run has no archive of it" >>"$problems"
      continue
    fi
    compare_archive "$m" "$gate" "$cand" >>"$problems"
    lines="$lines$(basename "$gate") of the gate: sha256 $(sha_hex "$gate")"$'\n'
  done

  {
    echo "real-app gate $(jq -r .url <<<"$run"), started $started, $(jq -r .conclusion <<<"$run")"
    [ "$apps" = "$default_apps" ] || echo "apps: $apps"
    [ -z "$accept" ] || echo "accepted limits: $(echo "$accept" | sed 's/^/#/; s/,/ #/g')"
    printf '%s' "$lines"
    if [ -s "$problems" ]; then
      sed 's/^/problem: /' "$problems"
    elif [ "$apps" = "$default_apps" ]; then
      echo "real apps: all ok"
    else
      echo "real apps ($apps): all ok (partial)"
    fi
  } >>"$record"
  cat "$record"
  [ ! -s "$problems" ] || die "the real apps are not all ok (above)"
}

case "$step" in
  archives) step_archives ;;
  apps) step_apps ;;
  all)
    step_archives
    step_apps
    ;;
esac
