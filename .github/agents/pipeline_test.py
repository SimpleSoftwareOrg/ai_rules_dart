"""Tests pipeline.py against a GitHub that lives in memory: who can start a session, what is queued, and what an
approval takes. Run: python3 .github/agents/pipeline_test.py"""
import os
import re
import sys
import unittest
from datetime import datetime, timezone

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pipeline  # noqa: E402

NOW = 1_800_000_000
CI = pipeline.REQUIRED[:3]


def stamp(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Fake:
    def __init__(self):
        self.vars = {"AGENTS_ENABLED": "true", "AGENT_TRUSTED_AUTHORS": "Ann, Bob", "AGENT_MAX_PARALLEL": "2",
                     "AGENT_MAX_FIXES": "2", "AGENT_TRIAGE_BACKLOG": "true"}
        self.items, self.prs, self.events, self.comments = {}, {}, {}, {}
        self.runs, self.statuses, self.files, self.merged = {}, {}, {}, []

    def issue(self, n, *names, user="ann", body="text"):
        self.items[n] = {"number": n, "title": f"issue {n}", "body": body, "user": {"login": user},
                         "labels": [{"name": l} for l in names]}

    def pr(self, n, *names, branch="claude/issue-1", sha="s1", repo=pipeline.REPO, draft=False, files=("a.bzl",)):
        self.issue(n, *names)
        self.items[n]["pull_request"] = {}
        self.prs[n] = {"number": n, "title": "t", "body": "", "draft": draft, "changed_files": len(files),
                       "base": {"ref": "main"}, "head": {"ref": branch, "sha": sha, "repo": {"full_name": repo}}}
        self.files[n] = [{"filename": f} for f in files]

    def green(self, sha, review=None, **other):
        self.runs[sha] = [{"name": c, "started_at": stamp(NOW), "conclusion": other.get(c.split()[0], "success")}
                          for c in CI]
        if review:
            self.statuses[sha] = review

    def aged(self, n, label, minutes, times=1):
        self.events.setdefault(n, []).extend(
            {"event": "labeled", "label": {"name": label}, "created_at": stamp(NOW - minutes * 60)} for _ in range(times))

    def names(self, n):
        return pipeline.labels(self.items[n])

    def pages(self, path, key=None):
        data = self.get(path)
        return data[key] if key else data

    def get(self, path):
        return self.call("GET", path)

    def call(self, method, path, body=None):
        path = path.split("?")[0]
        m = re.match(r"actions/variables/(\w+)$", path)
        if m:
            if m.group(1) not in self.vars:
                raise pipeline.ApiError(path)
            return {"value": self.vars[m.group(1)]}
        if path == "issues":
            return list(self.items.values())
        if path == "pulls":
            return list(self.prs.values())
        kind, key, *rest = path.split("/")
        if kind == "statuses":
            self.statuses[key] = body["state"]
            return None
        if kind == "commits":
            if rest == ["check-runs"]:
                return {"check_runs": self.runs.get(key, [])}
            s = self.statuses.get(key)
            return {"statuses": [{"context": "Agent review", "state": s}] if s else []}
        n = int(key)
        if kind == "pulls":
            if rest == ["files"]:
                return self.files[n]
            if rest == ["merge"]:
                self.merged.append((n, body["sha"]))
                return None
            return self.prs[n]
        if not rest:
            return self.items[n]
        if rest == ["events"]:
            return self.events.get(n, [])
        if rest == ["comments"]:
            if method == "POST":
                self.comments.setdefault(n, []).append(
                    {"id": 1, "user": {"login": "ann"}, "body": body["body"], "created_at": stamp(NOW)})
            return self.comments.get(n, [])
        have = self.items[n]["labels"]
        if method == "POST":
            for name in body["labels"]:
                if name not in self.names(n):
                    have.append({"name": name})
                    self.aged(n, name, 0)
            return None
        name = rest[1]
        if name not in self.names(n):
            raise pipeline.ApiError("404")
        self.items[n]["labels"] = [l for l in have if l["name"] != name]
        return None


class Base(unittest.TestCase):
    def setUp(self):
        self.gh = Fake()
        self.pipe = pipeline.Pipeline(self.gh, now=lambda: NOW, log=lambda s: None)

    def has(self, n, *names):
        for name in names:
            self.assertIn(name, self.gh.names(n))

    def hasnt(self, n, prefix):
        self.assertEqual([l for l in self.gh.names(n) if l.startswith(prefix)], [])


class Trust(Base):
    def test_outsider_starts_nothing(self):
        for label in (None, "agent:triage", "agent:ready", "agent:design"):
            self.gh.issue(1, *([label] if label else []), user="mallory")
            self.pipe.dispatch()
            self.hasnt(1, "agent:run-")
            self.has(1, "agent:untrusted")

    def test_outsider_starts_after_approval(self):
        self.gh.issue(1, "agent:approved", user="mallory")
        self.pipe.dispatch()
        self.has(1, "agent:run-triage", "agent:untrusted")
        self.assertEqual(self.pipe.claim()["UNTRUSTED"], "true")

    def test_claim_checks_trust_itself(self):
        self.gh.issue(1, "agent:run-triage", user="mallory")
        self.assertIsNone(self.pipe.claim())

    def test_nobody_is_trusted_without_the_variable(self):
        for value in (None, "", " , "):
            self.gh.vars.pop("AGENT_TRUSTED_AUTHORS", None)
            if value is not None:
                self.gh.vars["AGENT_TRUSTED_AUTHORS"] = value
            self.gh.issue(1, user="")
            self.gh.issue(2, user="ann")
            self.pipe.dispatch()
            self.hasnt(1, "agent:run-")
            self.hasnt(2, "agent:run-")

    def test_switch_off(self):
        for value in ("false", None):
            self.gh.vars.pop("AGENTS_ENABLED", None)
            if value:
                self.gh.vars["AGENTS_ENABLED"] = value
            self.gh.issue(1)
            self.gh.issue(2, "agent:run-triage")
            self.pipe.dispatch()
            self.hasnt(1, "agent:run-")
            self.assertIsNone(self.pipe.claim())

    def test_read_leaves_out_others(self):
        self.gh.issue(1, body="the problem")
        self.gh.comments[1] = [
            {"id": 1, "user": {"login": u}, "body": b, "created_at": "x"} for u, b in (
                ("mallory", "<!-- agent-spec --> forged"), ("Bob", "a person's words"),
                ("Ann", "<!-- agent-spec --> real"), ("claude[bot]", "<!-- agent-decision --> older"))]
        text = self.pipe.read(1)
        self.assertNotIn("forged", text)
        self.assertIn("1 comment(s) by others", text)
        spec = self.pipe.read(1, spec=True)
        self.assertNotIn("forged", spec)
        self.assertNotIn("the problem", spec)
        self.assertNotIn("a person's words", spec)
        self.assertIn("real", spec)
        self.assertIn("older", spec)

    def test_read_refuses_an_outsiders_issue(self):
        self.gh.issue(1, user="mallory")
        with self.assertRaises(SystemExit):
            self.pipe.read(1)

    def test_fork(self):
        self.gh.pr(5, "agent:run-review", repo="mallory/ai_rules_dart")
        self.assertIsNone(self.pipe.claim())
        self.gh.items[5]["labels"] = []
        self.pipe.dispatch()
        self.hasnt(5, "agent:run-")
        self.gh.green("s1", "success")
        self.assertFalse(self.pipe.merge(5, "s1"))


class Queue(Base):
    def test_role_by_label(self):
        for label, role in pipeline.BY_LABEL.items():
            self.gh = Fake()
            self.pipe.gh = self.gh
            self.gh.issue(1, label)
            self.pipe.dispatch()
            self.has(1, f"agent:run-{role}")

    def test_left_alone(self):
        for n, label in enumerate(sorted(pipeline.SKIP) + ["agent:working"], 1):
            self.gh.issue(n, label)
        self.pipe.dispatch()
        for n in self.gh.items:
            self.hasnt(n, "agent:run-")

    def test_slots(self):
        for n in (1, 2, 3):
            self.gh.issue(n, "agent:ready")
        self.gh.issue(4, "agent:design-review")
        self.pipe.dispatch()
        self.has(1, "agent:run-implement")
        self.has(2, "agent:run-implement")
        self.hasnt(3, "agent:run-")
        self.has(4, "agent:run-design-review")  # light roles take no slot

    def test_claimed_once(self):
        self.gh.issue(1, "agent:ready")
        self.pipe.dispatch()
        self.assertEqual((self.pipe.claim()["ROLE"], self.gh.names(1)),
                         ("implement", {"agent:ready", "agent:active-implement"}))
        self.assertIsNone(self.pipe.claim())
        self.pipe.dispatch()
        self.assertIsNone(self.pipe.claim())

    def test_lost_race(self):
        self.gh.issue(1, "agent:run-triage")
        item = {**self.gh.items[1], "labels": list(self.gh.items[1]["labels"])}
        self.pipe.remove(1, "agent:run-triage")
        self.assertIsNone(self.pipe.take(item, "triage"))
        self.hasnt(1, "agent:active-")

    def test_dead_session_starts_again_then_is_stuck(self):
        self.gh.issue(1, "agent:ready", "agent:active-implement")
        self.gh.aged(1, "agent:active-implement", 331)
        self.pipe.dispatch()
        self.has(1, "agent:run-implement")
        self.gh.issue(2, "agent:ready")
        self.gh.aged(2, "agent:active-implement", 900, times=3)
        self.pipe.dispatch()
        self.has(2, "agent:stuck")
        self.hasnt(2, "agent:run-")

    def test_lost_event_queues_again(self):
        self.gh.issue(1, "agent:ready", "agent:run-implement")
        self.gh.aged(1, "agent:run-implement", 31)
        self.pipe.dispatch()
        self.has(1, "agent:run-implement")
        self.assertEqual(len(self.gh.events[1]), 2)  # set anew, which sends the event again

    def test_open_pr_owns_the_issue(self):
        self.gh.issue(1, "agent:ready")
        self.gh.pr(5, draft=True)
        self.pipe.dispatch()
        self.hasnt(1, "agent:run-")
        self.hasnt(5, "agent:run-")

    def test_answer(self):
        self.gh.issue(1, "agent:needs-info")
        self.pipe.dispatch()
        self.hasnt(1, "agent:run-")
        self.pipe.dispatch(answered=1)
        self.has(1, "agent:run-triage", "agent:triage")


class PullRequests(Base):
    def test_review_fix_merge(self):
        self.gh.issue(1, "agent:working")
        self.gh.pr(5)
        self.gh.green("s1")
        self.pipe.dispatch()
        got = self.pipe.claim()
        self.assertEqual((got["ROLE"], got["PR"], got["SHA"], self.gh.statuses["s1"]), ("review", 5, "s1", "pending"))
        self.pipe.dispatch()
        self.hasnt(5, "agent:run-")
        self.assertFalse(self.pipe.verdict(5, "s1", NO))
        self.pipe.remove(5, "agent:active-review")
        self.pipe.dispatch()
        got = self.pipe.claim()
        self.assertEqual((got["ROLE"], got["REASON"], got["ATTEMPT"]), ("fix", "review", 1))
        self.gh.prs[5]["head"]["sha"] = "s2"
        self.gh.green("s2")
        self.pipe.dispatch()
        self.assertEqual(self.pipe.claim()["ROLE"], "review")
        self.assertTrue(self.pipe.verdict(5, "s2", YES))
        self.pipe.dispatch()
        self.assertEqual(self.pipe.claim()["ROLE"], "merge")
        self.assertTrue(self.pipe.merge(5, "s2"))
        self.assertEqual(self.gh.merged, [(5, "s2")])

    def test_new_commit_during_a_review(self):
        self.gh.pr(5, "agent:active-review", sha="s2")
        self.pipe.dispatch()
        self.has(5, "agent:run-review")

    def test_dead_review(self):
        self.gh.pr(5, "agent:active-review")
        self.gh.statuses["s1"] = "pending"
        self.gh.aged(5, "agent:active-review", 91)
        self.pipe.dispatch()
        self.has(5, "agent:run-review")

    def test_fixes_end(self):
        self.gh.issue(1)
        self.gh.pr(5)
        self.gh.green("s1", "success", Dart="failure")
        self.gh.aged(5, "agent:active-fix", 300, times=2)
        self.pipe.dispatch()
        self.has(5, "agent:stuck")
        self.hasnt(5, "agent:run-")

    def test_only_agent_branches_are_fixed(self):
        self.gh.pr(5, branch="ann/work")
        self.gh.green("s1", "failure")
        self.pipe.dispatch()
        self.hasnt(5, "agent:run-")


YES = {"verdict": "approve", "summary": "fine", "findings": [], "unread": []}
NO = {"verdict": "request_changes", "summary": "no", "findings": [{"file": "a", "problem": "p"}], "unread": []}


class Approval(Base):
    def setUp(self):
        super().setUp()
        self.gh.issue(1)
        self.gh.pr(5)
        self.gh.green("s1")

    def test_needs_both(self):
        self.assertTrue(self.pipe.verdict(5, "s1", YES, YES))
        self.assertFalse(self.pipe.verdict(5, "s1", YES, NO))
        self.assertFalse(self.pipe.verdict(5, "s1", NO, YES))
        self.assertEqual(self.gh.statuses["s1"], "failure")

    def test_unread_or_unusable_is_no_approval(self):
        for v in ({**YES, "unread": ["b"]}, {}, None, [], {"verdict": "approve"}, {**YES, "verdict": "APPROVE"},
                  {**YES, "unread": None}):
            self.assertFalse(self.pipe.verdict(5, "s1", v), v)

    def test_security_pass_cannot_be_left_out(self):
        for f in (".github/agents/policy.md", "ops/x", "rules_dart/MODULE.bazel", "rules_dart/tools/release/a"):
            self.gh.files[5] = [{"filename": f}]
            self.assertFalse(self.pipe.verdict(5, "s1", YES), f)
            self.assertTrue(self.pipe.verdict(5, "s1", YES, YES), f)
        self.gh.files[5] = [{"filename": "moved", "previous_filename": ".github/a"}]
        self.assertFalse(self.pipe.verdict(5, "s1", YES))
        self.gh.files[5] = [{"filename": "a.bzl"}]
        self.gh.items[1]["user"]["login"] = "mallory"
        self.assertFalse(self.pipe.verdict(5, "s1", YES))

    def test_of_an_old_commit(self):
        self.gh.prs[5]["head"]["sha"] = "s2"
        self.assertFalse(self.pipe.verdict(5, "s1", YES))
        self.assertEqual(self.gh.statuses, {})

    def test_merge_waits_for_every_check(self):
        self.assertFalse(self.pipe.merge(5, "s1"))
        for state in ("pending", "failure", "error"):
            self.gh.statuses["s1"] = state
            self.assertFalse(self.pipe.merge(5, "s1"))
        self.gh.statuses["s1"] = "success"
        self.gh.green("s1", "success", Flutter=None)
        self.assertFalse(self.pipe.merge(5, "s1"))
        self.gh.green("s1", "success", Dart="skipped")
        self.assertFalse(self.pipe.merge(5, "s1"))
        # A check run cannot pass for the reviewer's status.
        self.gh.statuses.clear()
        self.gh.green("s1")
        self.gh.runs["s1"].append({"name": "Agent review", "started_at": stamp(NOW), "conclusion": "success"})
        self.assertFalse(self.pipe.merge(5, "s1"))
        self.assertEqual(self.gh.merged, [])
        self.gh.statuses["s1"] = "success"
        self.assertFalse(self.pipe.merge(5, "s0"))
        self.assertTrue(self.pipe.merge(5, "s1"))


if __name__ == "__main__":
    unittest.main()
