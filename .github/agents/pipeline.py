#!/usr/bin/env python3
"""The agent pipeline's mechanics: what may run, what runs next, and what an approval is (README.md).

No model decides any of this. `dispatch` runs in GitHub Actions (agent-dispatch.yaml) and queues roles
as labels; the other commands run in a Claude cloud session, which a queued label starts (session.md).

  dispatch [--answered N]     queue what is due; N is an issue whose author answered a question
  claim [ROLE]                take one queued role and print its inputs, or NOTHING
  read N [--spec]             an issue's text by people and agents we trust; --spec: the agents' comments only
  prepare PR SHA              write ./review and check the pull request out in ./pr
  verdict PR SHA C [S]        comment and set `Agent review` from the passes' JSON files
  merge PR SHA                merge when all required checks of that commit are green
  finish ROLE N               release the role

State is on GitHub only, as labels on the issue or pull request: `agent:run-ROLE` is queued,
`agent:active-ROLE` is claimed. A claim removes the first; a session that finds it gone takes nothing.
Every command refuses when it cannot tell: no variable, no trust. Python 3.9, standard library, `gh`.
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

REPO = os.environ.get("AGENT_REPO") or os.environ.get("GITHUB_REPOSITORY") or "SimpleSoftwareOrg/ai_rules_dart"
REQUIRED = ("Dart CI conclusion", "Flutter CI conclusion", "PR commit messages", "Agent review")
# Role -> minutes after which a claimed one counts as dead. In the order a session takes them: what is nearly
# done first.
ROLES = {"merge": 20, "review": 90, "fix": 180, "design-review": 45, "implement": 330, "design": 60, "triage": 60}
HEAVY = {"triage", "design", "implement", "fix"}
PR_ROLES = {"merge", "review", "fix"}
BY_LABEL = {"agent:design-review": "design-review", "agent:ready": "implement", "agent:design": "design",
            "agent:triage": "triage"}
SKIP = {"agent:status", "agent:wontfix", "agent:stuck", "agent:needs-info", "ci-flake", "tracked"}
# These say something about an issue, not where it is in the pipeline.
NOT_STATE = {"agent:untrusted", "agent:approved", "agent:macos"}
QUEUE_MINUTES = 30  # a queued role no session took: its event was lost or over a cap
MAX_RETRIES = 3
WINDOW = 14 * 86400
PROTECTED = re.compile(r"^(\.github/|ops/|renovate\.json$|rules_[a-z]+/tools/release|rules_[a-z]+/MODULE\.bazel$)")
MARK = "<!-- agent-"


class ApiError(Exception):
    pass


class GitHub:
    """REST through `gh`: cloud sessions have no GraphQL, so no `gh pr` or `gh issue`."""

    def call(self, method, path, body=None):
        cmd = ["gh", "api", "-X", method, f"repos/{REPO}/{path}"]
        if body is not None:
            cmd += ["--input", "-"]
        p = subprocess.run(cmd, input=json.dumps(body) if body is not None else None, capture_output=True, text=True)
        if p.returncode:
            raise ApiError(f"{method} {path}: {p.stderr.strip()[:300]}")
        return json.loads(p.stdout) if p.stdout.strip() else None

    def get(self, path):
        return self.call("GET", path)

    def pages(self, path, key=None):
        out, page = [], 1
        while True:
            data = self.get(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
            items = data[key] if key else data
            out += items
            if len(items) < 100:
                return out
            page += 1


def labels(item):
    return {l["name"] for l in item["labels"]}


def epoch(stamp):
    return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


class Pipeline:
    def __init__(self, gh, env=None, now=time.time, log=lambda s: print(s, file=sys.stderr)):
        self.gh, self.env, self.now, self.log = gh, env or {}, now, log

    # --- settings and trust

    def setting(self, name, default=None):
        """A repository variable: given by the workflow, or read (a session has only the API)."""
        if name in self.env:
            return self.env[name] or default
        try:
            return self.gh.get(f"actions/variables/{name}")["value"] or default
        except ApiError:
            return default

    def enabled(self):
        return self.setting("AGENTS_ENABLED") == "true"

    def trusted_logins(self):
        return {s.strip().lower() for s in (self.setting("AGENT_TRUSTED_AUTHORS") or "").split(",") if s.strip()}

    def trusted(self, user):
        return ((user or {}).get("login") or "").lower() in self.trusted_logins()

    def may_start(self, issue):
        """A session holds its owner's rights on GitHub, so an outsider's issue starts none until a person
        who may label here has looked at it and set `agent:approved`."""
        return self.trusted(issue["user"]) or "agent:approved" in labels(issue)

    # --- labels

    def add(self, n, *names):
        self.gh.call("POST", f"issues/{n}/labels", {"labels": list(names)})

    def remove(self, n, name):
        """True when this call removed it."""
        try:
            self.gh.call("DELETE", f"issues/{n}/labels/{name}")
            return True
        except ApiError:
            return False

    def labeled(self, n, name):
        """When the label was set, newest last, in the last 14 days."""
        since = self.now() - WINDOW
        times = [epoch(e["created_at"]) for e in self.gh.pages(f"issues/{n}/events")
                 if e["event"] == "labeled" and e["label"]["name"] == name]
        return sorted(t for t in times if t >= since)

    # --- checks

    def checks(self, sha):
        """Required check -> 'success', 'failure' or None (running); a check that is missing is not in it."""
        out = {}
        runs = self.gh.pages(f"commits/{sha}/check-runs", "check_runs")
        for r in sorted(runs, key=lambda r: r["started_at"] or ""):
            if r["name"] in REQUIRED and r["name"] != "Agent review":
                c = r["conclusion"]
                out[r["name"]] = "failure" if c in ("failure", "timed_out") else "success" if c == "success" else None
        # `Agent review` is a commit status. A check run of that name is not the reviewer's.
        for s in self.gh.get(f"commits/{sha}/status?per_page=100")["statuses"]:
            if s["context"] == "Agent review":
                out["Agent review"] = {"success": "success", "pending": None}.get(s["state"], "failure")
        return out

    # --- dispatch

    def dispatch(self, answered=None):
        if not self.enabled():
            self.log("AGENTS_ENABLED is not true: nothing starts")
            return
        if answered and "agent:needs-info" in labels(self.gh.get(f"issues/{answered}")):
            self.remove(answered, "agent:needs-info")
        items = self.gh.pages("issues?state=open&sort=created&direction=asc")
        for item in items:
            self.expire(item)
        self.slots = int(self.setting("AGENT_MAX_PARALLEL", "2")) - sum(
            1 for i in items for r in HEAVY if self.busy(i, r))
        by_number = {i["number"]: i for i in items}
        prs = self.gh.pages("pulls?state=open")
        for pr in prs:
            if not pr["draft"] and self.ours(pr) and pr["number"] in by_number:
                self.pull_request(pr, by_number[pr["number"]])
        with_pr = {pr["head"]["ref"] for pr in prs if self.ours(pr)}
        for issue in items:
            # An issue with an open pull request belongs to that (fix and review), whatever its labels say.
            if "pull_request" not in issue and f"claude/issue-{issue['number']}" not in with_pr:
                self.issue(issue)

    @staticmethod
    def ours(pr):
        return ((pr["head"].get("repo") or {}).get("full_name") or "").lower() == REPO.lower()

    @staticmethod
    def busy(item, role):
        return bool(labels(item) & {f"agent:run-{role}", f"agent:active-{role}"})

    def drop(self, item, name):
        self.remove(item["number"], name)
        item["labels"] = [l for l in item["labels"] if l["name"] != name]

    def expire(self, item):
        for role, minutes in ROLES.items():
            for name, limit in ((f"agent:active-{role}", minutes), (f"agent:run-{role}", QUEUE_MINUTES)):
                if name not in labels(item):
                    continue
                times = self.labeled(item["number"], name)
                if times and self.now() - times[-1] > limit * 60:
                    self.log(f"#{item['number']}: {name} is older than {limit} min, dropped")
                    self.drop(item, name)

    def queue(self, item, role, limit=None):
        n = item["number"]
        if self.busy(item, role):
            return False
        if limit is not None and len(self.labeled(n, f"agent:active-{role}")) >= limit:
            self.log(f"#{n}: {limit} {role} sessions did not move it on")
            self.add(n, "agent:stuck")
            return False
        if role in HEAVY:
            if self.slots <= 0:
                self.log(f"#{n}: {role} waits for a slot")
                return False
            self.slots -= 1
        self.log(f"#{n}: queue {role}")
        self.add(n, f"agent:run-{role}")
        return True

    def pull_request(self, pr, item):
        if "agent:stuck" in labels(item):
            return
        checks = self.checks(pr["head"]["sha"])
        if "Agent review" not in checks:
            # The claim of a review sets the status, so a commit without one was pushed after it. The
            # session that reviews the commit before may still run: its verdict is on that commit.
            if "agent:run-review" not in labels(item):
                self.drop(item, "agent:active-review")
                self.queue(item, "review")
            return
        if checks["Agent review"] is None:
            self.queue(item, "review")  # unless one runs; else the session died
        if "failure" in checks.values():
            if pr["head"]["ref"].startswith("claude/"):
                self.queue(item, "fix", int(self.setting("AGENT_MAX_FIXES", "5")))
        elif all(checks.get(c) == "success" for c in REQUIRED):
            self.queue(item, "merge", MAX_RETRIES)

    def issue(self, issue):
        have = labels(issue)
        if have & SKIP:
            return
        if not self.trusted(issue["user"]) and "agent:untrusted" not in have:
            self.add(issue["number"], "agent:untrusted")
        if not self.may_start(issue):
            return
        for name, role in BY_LABEL.items():
            if name in have:
                self.queue(issue, role, MAX_RETRIES)
                return
        if any(l.startswith("agent:") and l not in NOT_STATE for l in have):
            return
        if self.setting("AGENT_TRIAGE_BACKLOG") == "true" and self.queue(issue, "triage", MAX_RETRIES):
            self.add(issue["number"], "agent:triage")

    # --- a session

    def claim(self, only=None):
        if not self.enabled():
            return None
        items = self.gh.pages("issues?state=open&sort=created&direction=asc")
        for role in ROLES:
            if only and role != only:
                continue
            for item in items:
                if f"agent:run-{role}" not in labels(item) or ("pull_request" in item) != (role in PR_ROLES):
                    continue
                out = self.take(item, role)
                if out:
                    return out
        return None

    def take(self, item, role):
        n = item["number"]
        out = {"ROLE": role, "REPO": REPO}
        source = item
        if role in PR_ROLES:
            pr = self.gh.get(f"pulls/{n}")
            if not self.ours(pr):
                return None
            sha = pr["head"]["sha"]
            out.update(PR=n, SHA=sha, BRANCH=pr["head"]["ref"])
            m = re.match(r"^claude/issue-(\d+)$", pr["head"]["ref"])
            source = self.gh.get(f"issues/{m.group(1)}") if m else None
        elif not self.may_start(item):
            return None
        if not self.remove(n, f"agent:run-{role}"):
            return None  # another session has it
        self.add(n, f"agent:active-{role}")
        if role not in PR_ROLES:
            out["ISSUE"] = n
        out["UNTRUSTED"] = str(bool(source) and not self.trusted(source["user"])).lower()
        if role == "review":
            self.status(sha, "pending", "reviewing")
        if role == "fix":
            out["REASON"] = "review" if self.checks(sha).get("Agent review") == "failure" else "ci"
            out["ATTEMPT"] = max(1, len(self.labeled(n, "agent:active-fix")))
            out["MAX_FIXES"] = self.setting("AGENT_MAX_FIXES", "5")
        return out

    def read(self, n, spec=False):
        """What a session may read of an issue. Anybody can comment on a public repository, with our
        markers too, so the author decides, not the text."""
        issue = self.gh.get(f"issues/{n}")
        ours = self.trusted_logins() | {"claude[bot]"}
        parts, left_out = [], 0
        if not spec:
            if not self.may_start(issue):
                raise SystemExit(f"#{n} is by an author we do not trust and has no agent:approved")
            parts.append(f"# #{n} {issue['title']}\nby {issue['user']['login']}\n\n{issue['body'] or ''}")
        for c in self.gh.pages(f"issues/{n}/comments"):
            if c["user"]["login"].lower() not in ours:
                left_out += 1
            elif not spec or c["body"].lstrip().startswith(MARK):
                parts.append(f"## comment {c['id']} by {c['user']['login']}, {c['created_at']}\n\n{c['body']}")
        parts.append(f"({left_out} comment(s) by others left out)")
        return "\n\n".join(parts)

    def status(self, sha, state, text):
        self.gh.call("POST", f"statuses/{sha}", {"state": state, "context": "Agent review", "description": text})

    def needs_security(self, pr):
        """A protected path, or an issue by an author we do not trust."""
        for f in self.gh.pages(f"pulls/{pr['number']}/files"):
            if PROTECTED.match(f["filename"]) or PROTECTED.match(f.get("previous_filename") or ""):
                return True
        # The API lists 3000 files at most; a larger change is read as one that needs both passes.
        if pr["changed_files"] >= 3000:
            return True
        m = re.match(r"^claude/issue-(\d+)$", pr["head"]["ref"])
        return bool(m) and not self.trusted(self.gh.get(f"issues/{m.group(1)}")["user"])

    def verdict(self, n, sha, correctness, security=None):
        pr = self.gh.get(f"pulls/{n}")
        if pr["head"]["sha"] != sha:
            self.log(f"the head is {pr['head']['sha']} now, not {sha}: no verdict, a new review is queued")
            return False
        passes = [("correctness", correctness)]
        if security is not None:
            passes.append(("security", security))
        elif self.needs_security(pr):
            passes.append(("security", {"verdict": "request_changes", "summary": "This change needs the security "
                                        "pass, and the review did not do one.", "findings": [], "unread": []}))
        ok, text = True, f"<!-- agent-review -->\nReview of {sha}\n"
        for name, v in passes:
            v = self.whole(v)
            ok = ok and v["verdict"] == "approve"
            text += f"\n### {name}: {v['verdict']}\n\n{v['summary']}\n\n"
            for f in v["findings"]:
                line = f":{f['line']}" if f.get("line") else ""
                text += f"- `{f['file']}{line}`: {f['problem']}" + (f" → {f['fix']}" if f.get("fix") else "") + "\n"
        self.gh.call("POST", f"issues/{n}/comments", {"body": text})
        self.status(sha, "success" if ok else "failure", "approved" if ok else "changes requested")
        return ok

    @staticmethod
    def whole(v):
        """An approval covers the whole change or it is none."""
        if not isinstance(v, dict) or v.get("verdict") not in ("approve", "request_changes") \
                or not isinstance(v.get("unread"), list) or not isinstance(v.get("findings"), list):
            return {"verdict": "request_changes", "summary": "The pass gave no usable verdict.", "findings": []}
        v = dict(v, summary=v.get("summary") or "", findings=list(v["findings"]))
        if v["verdict"] == "approve" and v["unread"]:
            v["verdict"] = "request_changes"
            v["findings"] += [{"file": f, "problem": "not read by the review; nothing is known to be wrong"}
                              for f in v["unread"]]
        return v

    def merge(self, n, sha):
        pr = self.gh.get(f"pulls/{n}")
        if pr["draft"] or not self.ours(pr) or pr["base"]["ref"] != "main" or pr["head"]["sha"] != sha:
            self.log(f"#{n} at {sha} is not a pull request to merge")
            return False
        checks = self.checks(sha)
        missing = [c for c in REQUIRED if checks.get(c) != "success"]
        if missing:
            self.log(f"not merged, waits for: {', '.join(missing)}. The dispatcher queues the merge when they pass.")
            return False
        # GitHub refuses when the head moved or main's rules are not met. Merged as the session's user, not with
        # GITHUB_TOKEN, whose merges start no push workflow and so no release.
        self.gh.call("PUT", f"pulls/{n}/merge", {"sha": sha, "merge_method": "merge"})
        self.log(f"#{n} merged")
        return True


def git(*args, cwd=None, ok=(0,)):
    p = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if p.returncode not in ok:
        raise SystemExit(f"git {' '.join(args)}: {p.stderr.strip()}")
    return p


def prepare(pipe, n, sha):
    pr = pipe.gh.get(f"pulls/{n}")
    if pr["head"]["sha"] != sha:
        raise SystemExit(f"the head is {pr['head']['sha']} now, not {sha}; a new review is queued")
    base = f"origin/{pr['base']['ref']}"
    git("fetch", "-q", "origin", pr["base"]["ref"], sha)
    if not Path("pr").exists():
        git("worktree", "add", "-q", "--detach", "pr", sha)
    # What merging this commit does to the base. The three-dot diff is not that for a branch that merged
    # another one (#274 showed 239 files where a merge changed 95). Status 1 is a conflict.
    p = git("merge-tree", "--write-tree", base, sha, ok=(0, 1))
    change = [base, p.stdout.split("\n")[0]] if p.returncode == 0 else [f"{base}...{sha}"]
    out = Path("review")
    out.mkdir(exist_ok=True)
    (out / "changes.diff").write_text(git("diff", *change).stdout)
    files = git("diff", "--numstat", "--no-renames", *change).stdout
    (out / "files.txt").write_text(files)
    (out / "description.md").write_text(f"# {pr['title']}\n\n{pr['body'] or ''}")
    names = [l.split("\t")[2] for l in files.splitlines()]
    protected = [f for f in names if PROTECTED.match(f)]
    security = pipe.needs_security(pr) or bool(protected)
    (out / "security.txt").write_text("".join(f + "\n" for f in (protected or names) if security))
    print(f"{len(names)} files in the change" + ("" if p.returncode == 0 else "; it conflicts with the base"))
    print(f"SECURITY_PASS={str(security).lower()}")


def main(argv):
    if not argv:
        raise SystemExit(__doc__)
    cmd, args = argv[0], argv[1:]
    names = ("AGENTS_ENABLED", "AGENT_TRUSTED_AUTHORS", "AGENT_MAX_PARALLEL", "AGENT_MAX_FIXES", "AGENT_TRIAGE_BACKLOG")
    # Only the dispatcher's workflow passes the settings in. A session reads them from GitHub: its environment
    # is the session's own to change.
    env = {k: os.environ[k] for k in names if k in os.environ} if cmd == "dispatch" else {}
    pipe = Pipeline(GitHub(), env)
    if cmd == "dispatch":
        pipe.dispatch(int(args[1]) if args[:1] == ["--answered"] else None)
    elif cmd == "claim":
        got = pipe.claim(args[0] if args else None)
        print("\n".join(f"{k}={v}" for k, v in got.items()) if got else "NOTHING")
    elif cmd == "read":
        print(pipe.read(int(args[0]), "--spec" in args))
    elif cmd == "prepare":
        prepare(pipe, int(args[0]), args[1])
    elif cmd == "verdict":
        ok = pipe.verdict(int(args[0]), args[1], *[json.loads(Path(f).read_text()) for f in args[2:4]])
        print("approved" if ok else "not approved")
    elif cmd == "merge":
        pipe.merge(int(args[0]), args[1])
    elif cmd == "finish":
        pipe.remove(int(args[1]), f"agent:active-{args[0]}")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
