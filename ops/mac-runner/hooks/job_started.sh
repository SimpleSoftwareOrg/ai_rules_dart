#!/bin/bash
# Only trusted code runs here: main's copy of a workflow (main takes only reviewed, green
# pull requests), and the jobs of the people the owner lists in `allow-actors` beside this hook
# (one `login id` pair per line, `#` comments; ids from `gh api users/<login> --jq .id`). The
# list lives on this Mac only, so no pull request can widen it.
#
# A job of somebody on the list runs when all of these hold, else it is refused:
# - the workflow file is one of this repository's (`GITHUB_WORKFLOW_REF`), read from a branch
#   (`refs/heads/...`) for a push or a dispatch, or from a pull request's merge ref
#   (`refs/pull/<n>/merge`) for a `pull_request` event. No other event, no tag: the repository
#   has no tag ruleset, so any token that can push could tag unreviewed code;
# - the event (GITHUB_EVENT_PATH) is about this repository, and for a pull request its head
#   and base repository are this repository: a fork's pull request never runs here;
# - the actor (login and id) and the triggering actor (login) are on the list, and so is the
#   event's sender (id): a re-run by a listed person of a stranger's push is refused.
# Never, whoever asks: the branches in `refused_refs` below (optlab's, real-apps-gate), pull
# requests from or into them, and the workflows in `refused_workflows` (optlab.yaml,
# real-apps.yaml), on any branch (hosted only).
# GITHUB_WORKFLOW_REF names the workflow file and the ref it was read from (the caller's, for a
# reusable workflow), split at its FIRST `@`: a workflow file path holds no `@`, a branch name
# may (`x@refs/heads/main`), so the ref must equal refs/heads/main as a whole, never match a
# pattern. To try a branch here without the list, put its exact ref in allow-refs beside this hook
# (one per line, `#` comments, e.g. `refs/heads/ci/my-branch`),
# and take it out after. A line may pin the commit as a second field, the full sha
# (`refs/heads/ci/my-branch 0123...`): then only a job whose GITHUB_SHA is that commit runs, so
# nobody else who can push to the branch runs code here meanwhile. For a `pull_request` event
# GITHUB_SHA is the merge commit, so try a branch by push or dispatch. A line with any other
# second field, or more fields, allows nothing.
wf="${GITHUB_WORKFLOW_REF:-}"
file="${wf%%@*}"
ref="${wf#*@}"
trusted=false
if [ -n "$wf" ] && [ "$file" != "$wf" ]; then
  case "$file" in
    "$GITHUB_REPOSITORY"/.github/workflows/*) [ "$ref" = refs/heads/main ] && trusted=true ;;
  esac
  allow="$(dirname "$0")/allow-refs"
  if [ "$trusted" = false ] && [ -f "$allow" ]; then
    case "$file" in
      "$GITHUB_REPOSITORY"/.github/workflows/*)
        while read -r aref asha extra || [ -n "$aref" ]; do
          case "$aref" in '' | '#'*) continue ;; esac
          [ "$aref" = "$ref" ] && [ -z "$extra" ] || continue
          if [ -z "$asha" ]; then
            trusted=true; echo "job_started: $wf allowed by allow-refs"; break
          fi
          if [[ "$asha" =~ ^[0-9a-f]{40}$ ]] && [ "${GITHUB_SHA:-}" = "$asha" ]; then
            trusted=true; echo "job_started: $wf at $asha allowed by allow-refs"; break
          fi
        done < "$allow" ;;
    esac
  fi
  actors="${0%/*}/allow-actors"
  [ "$0" = "${0%/*}" ] && actors=./allow-actors
  if [ "$trusted" = false ] && [ -f "$actors" ]; then
    case "$file" in
      "$GITHUB_REPOSITORY"/.github/workflows/*)
        # Absolute path: nothing a job may set (PATH) decides which program reads the event.
        if verdict="$(/usr/bin/python3 -I - "$actors" "$ref" "${0%/*}" <<'PY' 2>&1
import json, os, pwd, re, stat, sys
actors_file, ref, hooks = sys.argv[1], sys.argv[2], sys.argv[3]
# The hook passes three arguments. Its test runs this program alone with a fourth, which stands in
# for the user ids (root, and the user the hook runs as), so it tests the marker checks without root.
ids = json.loads(sys.argv[4]) if len(sys.argv) > 4 else {}
ROOT, UID = ids.get("root", 0), ids.get("uid", os.getuid())
env = os.environ
MIVR = "19507580"
listed = {}
for line in open(actors_file):
    f = line.split("#", 1)[0].split()
    if len(f) == 2 and re.fullmatch(r"[0-9]+", f[1]):
        # The id of Mivr belongs to the login Mivr only, and Mivr has no other id: a line that
        # pairs them otherwise is a typo, and could let another login re-run the jobs of Mivr.
        if (f[0] == "Mivr") != (f[1] == MIVR):
            print(f"ignoring the line \"{f[0]} {f[1]}\" in allow-actors: {MIVR} is the id of Mivr, and only of Mivr", file=sys.stderr)
            continue
        listed[f[0]] = f[1]
# Anybody but Mivr on the list runs only when the runners run as a user of their own
# without credentials (README, "Only Mivr until the runners have a user of their own"): a file
# `separate-user` beside this hook, owned by root, writable by nobody else, not a link, whose
# first word is the user this hook runs as, and that user is not root. A job runs as that user,
# so it cannot make such a file; while the runners run as the owner, the other lines are ignored.
def separate_user():
    try:
        st = os.lstat(os.path.join(hooks, "separate-user"))
        if not stat.S_ISREG(st.st_mode) or st.st_uid != ROOT or st.st_mode & 0o022:
            return False
        with open(os.path.join(hooks, "separate-user")) as f:
            words = f.read().split()
        return UID != ROOT and words[:1] == [pwd.getpwuid(UID).pw_name]
    except (OSError, KeyError):
        return False
if not separate_user():
    others = sorted(k for k, v in listed.items() if v != MIVR)
    if others:
        print(f"ignoring {', '.join(others)} in allow-actors: the runners do not run as a user of their own (no valid separate-user)", file=sys.stderr)
    listed = {k: v for k, v in listed.items() if v == MIVR}
def no(why):
    print(why)
    sys.exit(1)
event, repo = env.get("GITHUB_EVENT_NAME", ""), env.get("GITHUB_REPOSITORY", "")
if event in ("push", "workflow_dispatch"):
    if not ref.startswith("refs/heads/"):
        no(f"a {event} of {ref}, not of a branch")
elif event == "pull_request":
    if not re.fullmatch(r"refs/pull/[0-9]+/merge", ref):
        no(f"a pull_request run of {ref}")
else:
    no(f"event {event or 'none'} is only trusted from main")
try:
    ev = json.load(open(env["GITHUB_EVENT_PATH"]))
except Exception as e:
    no(f"no readable event ({type(e).__name__})")
if (ev.get("repository") or {}).get("full_name") != repo:
    no("the event is about another repository")
if event == "pull_request":
    pr = ev.get("pull_request") or {}
    head, base = pr.get("head") or {}, pr.get("base") or {}
    if (head.get("repo") or {}).get("full_name") != repo or (base.get("repo") or {}).get("full_name") != repo:
        no(f"a pull request from {(head.get('repo') or {}).get('full_name')}, not from a branch of {repo}")
actor, actor_id = env.get("GITHUB_ACTOR", ""), env.get("GITHUB_ACTOR_ID", "")
if listed.get(actor) != actor_id or not actor_id:
    no(f"actor {actor} ({actor_id or 'no id'}) is not in allow-actors")
if env.get("GITHUB_TRIGGERING_ACTOR", "") not in listed:
    no(f"triggering actor {env.get('GITHUB_TRIGGERING_ACTOR') or 'none'} is not in allow-actors. "
       "A re-run of failed jobs keeps the first attempt's route to this Mac: re-run all jobs "
       "(the route then picks hosted), or ask a listed person to re-run")
sender = str((ev.get("sender") or {}).get("id", ""))
if sender not in listed.values():
    no(f"the event's sender ({sender or 'none'}) is not in allow-actors")
print(f"{actor} on a branch of {repo}")
PY
)"; then
          trusted=true; echo "job_started: $wf allowed by allow-actors: $verdict"
        else
          echo "job_started: allow-actors does not allow it: $verdict"
        fi ;;
    esac
  fi
fi
# Never here, also when main or a list allowed it: branches whose runs stay on hosted runners,
# as `case` patterns of refs. A run on such a branch, and a pull request from or into one, is
# refused. optlab/*: the optlab study, by the owner's standing instruction. real-apps-gate:
# real-apps.yaml builds other people's apps there (Wonderous, DevTools). Add a branch here, and to
# runner-route.yaml's `ours`, which keeps the same runs hosted.
refused_refs=('refs/heads/optlab/*' 'refs/heads/real-apps-gate')
for pattern in "${refused_refs[@]}"; do
  # shellcheck disable=SC2254 # the pattern is matched as a pattern
  case "$ref" in $pattern) trusted=false; echo "job_started: refusing $ref (never on this runner: $pattern)" ;; esac
  if [ "${GITHUB_EVENT_NAME:-}" = pull_request ]; then
    # shellcheck disable=SC2254
    case "refs/heads/${GITHUB_HEAD_REF:-}" in $pattern) trusted=false; echo "job_started: refusing a pull request from ${GITHUB_HEAD_REF} (never on this runner: $pattern)" ;; esac
    # shellcheck disable=SC2254
    case "refs/heads/${GITHUB_BASE_REF:-}" in $pattern) trusted=false; echo "job_started: refusing a pull request into ${GITHUB_BASE_REF} (never on this runner: $pattern)" ;; esac
  fi
done
# And workflows that never run here, on any branch, main included: optlab's, and real-apps.yaml (a
# copy of it on another branch must not build other people's apps here either).
refused_workflows=(optlab.yaml optlab.yml real-apps.yaml real-apps.yml)
for name in "${refused_workflows[@]}"; do
  [ "$file" = "${file%/.github/workflows/"$name"}" ] || { trusted=false; echo "job_started: refusing $name (never on this runner)"; }
done
[ "$trusted" = true ] || { echo "job_started: refusing ${wf:-a job with no GITHUB_WORKFLOW_REF} (event ${GITHUB_EVENT_NAME:-?}, sha ${GITHUB_SHA:-?}): only main's workflows and the jobs of allow-actors run on this runner"; exit 1; }
# Everything a job writes lives on the SSD; without it mounted, run no job.
[ -d "$HOME" ] || { echo "job_started: $HOME is missing (is the SSD mounted?)"; exit 1; }
# Homebrew's system git config names the macOS keychain as a credential helper, before the job's own.
# Nobody answers its dialog here, so an agent's `git push` hung for 33 minutes (run 49039559306).
# Without the system config git asks only the helpers the job sets; it never prompts either.
if [ -n "${GITHUB_ENV:-}" ]; then
  printf '%s\n' GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 >> "$GITHUB_ENV"
fi
# setup-bazel rewrites ~/.bazelrc; start every job from an empty one anyway.
: > "$HOME/.bazelrc"
mkdir -p "$TMPDIR"
# Xcode keeps DerivedData where the account's Xcode settings say (the SSD), not
# under $HOME, and a job's stock `flutter build ios` (project "Runner") leaves
# Clang modules keyed by paths the next job reuses with other files. So an Xcode
# job starts without them. But every runner instance (and the person at the Mac)
# shares that one folder: deleted while another instance builds, it fails that
# build (#226: a dispatcher sweep on the second instance, every 2 minutes). Only
# the instance that takes Xcode jobs (label ai-rules-mac; install.sh writes
# owns-xcode beside this hook) cleans it, and never for a sweep, which runs no Xcode.
[ -f "$(dirname "$0")/owns-xcode" ] || exit 0
case "$file" in */agent-dispatch.yaml) exit 0 ;; esac
dd="$(defaults read com.apple.dt.Xcode IDECustomDerivedDataLocation 2>/dev/null)"
[ -n "$dd" ] || dd="$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory | awk '{print $2}')/Library/Developer/Xcode/DerivedData"
rm -rf "$dd/ModuleCache.noindex" "$dd"/Runner-* 2>/dev/null
exit 0
