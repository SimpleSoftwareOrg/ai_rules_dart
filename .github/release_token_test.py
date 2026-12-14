"""Guard: PUBLISH_TOKEN, the maintainer's token of the environment `release`, and the jobs that hold it.

Every process of a job can read the job's secrets. So such a job runs no action, no checkout and no script of the
repository, has no permission of its own, and takes from other jobs only values that they have checked; the one
exception is publish-to-bcr, pinned to a commit and given a checked tag. The scripts of these jobs are in the YAML,
because there is no checkout; they run here against a fake `gh`.

Run: python3 .github/release_token_test.py   (needs PyYAML, bash and jq; the pre-commit hook installs PyYAML)
"""
import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
WORKFLOWS = {p.name: yaml.safe_load(p.read_text()) for p in sorted((HERE / "workflows").glob("*.y*ml"))}
PUBLISH = {"dart-publish.yaml": "rules_dart", "flutter-publish.yaml": "rules_flutter"}
SHA, MAIN, OTHER = "a" * 40, "b" * 40, "c" * 40
BRANCH = "release/floor-0.41.0"

# Answers like the API, through the caller's --jq. data/<name>.json is the answer; a missing one is an error.
FAKE_GH = r"""#!/usr/bin/env bash
jq -cn --arg token "$GH_TOKEN" '{token: $token, args: $ARGS.positional}' --args -- "$@" >>"$FAKE_DATA/calls"
filter=.
prev=""
for a in "$@"; do [ "$prev" != --jq ] || filter="$a"; prev="$a"; done
case "$*" in
  "api repos/o/r/git/ref/heads/main "*) f=main ;;
  "api repos/o/r/git/ref/heads/release/"*) f=branch ;;
  "api repos/o/r/pulls/3 "*) f=pull ;;
  "api repos/o/r/pulls -f"*) f=opened ;;
  "api -X PUT repos/o/r/pulls/3/merge "*) f=merged ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
jq -r "$filter" "$FAKE_DATA/$f.json"
"""


def holders():
    """(workflow, job name, job) of every job with steps that has the environment or names the secret."""
    for name, wf in WORKFLOWS.items():
        for job_name, job in wf["jobs"].items():
            if "steps" in job and ("'release'" in str(job.get("environment")) or job.get("environment") == "release"
                                   or "secrets.PUBLISH_TOKEN" in json.dumps(job)):
                yield name, job_name, job


def run_step(step, env, answers=None):
    """Runs a step's script as the runner does. Returns (exit code, step output, log, calls of gh)."""
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        (root / "bin").mkdir()
        (root / "bin/gh").write_text(FAKE_GH)
        (root / "bin/gh").chmod(0o755)
        for name, value in (answers or {}).items():
            (root / f"{name}.json").write_text(json.dumps(value))
        for name in ("output", "summary", "calls"):
            (root / name).touch()
        done = subprocess.run(
            ["bash", "-e", "-c", step["run"]], capture_output=True, text=True, check=False, cwd=d,
            env={"PATH": f"{root}/bin:{os.environ['PATH']}", "FAKE_DATA": d, "REPO": "o/r",
                 "GITHUB_OUTPUT": f"{root}/output", "GITHUB_STEP_SUMMARY": f"{root}/summary", **env})
        calls = [json.loads(line) for line in (root / "calls").read_text().splitlines()]
        return done.returncode, (root / "output").read_text(), done.stdout + done.stderr, calls


class Structure(unittest.TestCase):
    def test_the_jobs_with_the_token_are_known(self):
        self.assertEqual({(w, j) for w, j, _ in holders()},
                         {("dart-floor-pr.yaml", "act"), ("dart-publish.yaml", "token"), ("flutter-publish.yaml", "token")})

    def test_they_run_nothing_from_outside(self):
        for wf, name, job in holders():
            with self.subTest(f"{wf}: {name}"):
                self.assertEqual([s["uses"] for s in job["steps"] if "uses" in s], [])
                self.assertEqual(job.get("permissions"), {})
                for step in job["steps"]:
                    self.assertNotRegex(step["run"], r"bazel|\.sh\b|curl|\$\{\{")

    def test_they_take_no_input_directly(self):
        for wf, name, job in holders():
            with self.subTest(f"{wf}: {name}"):
                self.assertNotRegex(json.dumps(job), r"inputs\.|github\.event|github\.ref_name")

    def test_publish_gets_the_checked_tag_and_is_pinned(self):
        for name, module in PUBLISH.items():
            with self.subTest(name):
                jobs = WORKFLOWS[name]["jobs"]
                publish, check = jobs["publish"], jobs.get("check", {})
                self.assertRegex(publish["uses"], r"^bazel-contrib/publish-to-bcr/.*@[0-9a-f]{40}$")
                self.assertEqual(publish["with"]["tag_name"], "${{ needs.check.outputs.tag }}")
                self.assertIn("check", publish["needs"])
                self.assertNotIn("inputs.", json.dumps(publish))
                # By a commit, so the registry would refuse its attestations.
                self.assertIs(publish["with"]["attest"], False)
                self.assertEqual(check["outputs"], {"tag": "${{ steps.check.outputs.tag }}"})
                self.assertNotIn("environment", check)
                self.assertNotIn("secrets.", json.dumps(check))
                self.assertEqual(check["steps"][-1]["run"], f'bash .github/workflows/release_check.sh {module} "$TAG"')


class Token(unittest.TestCase):
    """The `token` job of the publish workflows."""

    def test_it(self):
        for name in PUBLISH:
            with self.subTest(name):
                step = WORKFLOWS[name]["jobs"]["token"]["steps"][0]
                self.assertEqual(run_step(step, {"PUBLISH_TOKEN": "t", "TAG": "x-v1.2.3"})[:2], (0, "there=true\n"))
                code, output, log, _ = run_step(step, {"PUBLISH_TOKEN": "", "TAG": "x-v1.2.3"})
                self.assertEqual(code, 0)
                self.assertTrue(output.startswith("attention=x-v1.2.3 is not published to the registry: "), output)
                self.assertIn("::warning", log)

    def test_the_issue_gets_it(self):
        for name in PUBLISH:
            outputs = WORKFLOWS[name][True]["workflow_call"].get("outputs", {})
            self.assertEqual(outputs.get("attention", {}).get("value"), "${{ jobs.token.outputs.attention }}")


class Act(unittest.TestCase):
    """The `act` job of dart-floor-pr.yaml: opens or merges the floor pull request."""

    def act(self, answers=None, **env):
        step = WORKFLOWS["dart-floor-pr.yaml"]["jobs"]["act"]["steps"][0]
        ref = lambda sha: {"object": {"sha": sha}}
        good = {
            "main": ref(MAIN), "branch": ref(SHA), "opened": {"html_url": "URL"}, "merged": {"message": "Merged"},
            "pull": {"state": "open", "draft": False, "base": {"ref": "main"}, "created_at": "2099-01-01T00:00:00Z",
                     "head": {"ref": BRANCH, "sha": SHA, "repo": {"full_name": "o/r"}}},
        }
        good.update(answers or {})
        good = {k: v for k, v in good.items() if v is not None}
        return run_step(step, {"GH_TOKEN": "t", "ACTION": "merge", "VERSION": "0.41.0", "SHA": SHA, "NUMBER": "3",
                               "BASE": MAIN, **env}, good)

    @staticmethod
    def writes(calls):
        return [c["args"] for c in calls if "-f" in c["args"] or "-X" in c["args"]]

    def test_merge_names_the_proven_commit(self):
        code, output, log, calls = self.act()
        self.assertEqual((code, output), (0, ""), log)
        self.assertEqual(self.writes(calls), [["api", "-X", "PUT", "repos/o/r/pulls/3/merge", "-f", "merge_method=merge",
                                               "-f", f"sha={SHA}", "--jq", ".message"]])

    def test_open(self):
        code, output, log, calls = self.act(ACTION="open", NUMBER="", BASE="")
        self.assertEqual((code, output), (0, ""), log)
        (args,) = self.writes(calls)
        self.assertEqual(args[:8], ["api", "repos/o/r/pulls", "-f", "title=chore(flutter): require ai_rules_dart 0.41.0",
                                    "-f", f"head={BRANCH}", "-f", "base=main"])
        self.assertIn("Opened automatically by the release workflow", args[9])
        self.assertIn("token of the maintainer, not by hand", args[9])

    def test_what_changed_since_the_proof_stops_it(self):
        pull = {"state": "open", "draft": False, "base": {"ref": "main"}, "created_at": "2099-01-01T00:00:00Z",
                "head": {"ref": BRANCH, "sha": SHA, "repo": {"full_name": "o/r"}}}
        head = pull["head"]
        cases = {
            "another commit": {"pull": {**pull, "head": {**head, "sha": OTHER}}},
            "another base": {"pull": {**pull, "base": {"ref": "evil"}}},
            "another branch": {"pull": {**pull, "head": {**head, "ref": "evil"}}},
            "a fork": {"pull": {**pull, "head": {**head, "repo": {"full_name": "x/r"}}}},
            "closed": {"pull": {**pull, "state": "closed"}},
            "a draft": {"pull": {**pull, "draft": True}},
            "main moved": {"main": {"object": {"sha": OTHER}}},
        }
        for name, answers in cases.items():
            with self.subTest(name):
                code, output, log, calls = self.act(answers)
                self.assertEqual((code, output, self.writes(calls)), (0, "", []), log)
        with self.subTest("for more than a day"):
            code, output, log, calls = self.act({"main": {"object": {"sha": OTHER}},
                                                 "pull": {**pull, "created_at": "2001-01-01T00:00:00Z"}})
            self.assertEqual((code, self.writes(calls)), (0, []), log)
            self.assertIn("attention=the floor pull request https://github.com/o/r/pull/3 is open for more than a day", output)
        with self.subTest("open: the branch moved"):
            code, output, log, calls = self.act({"branch": {"object": {"sha": OTHER}}}, ACTION="open")
            self.assertEqual((code, output, self.writes(calls)), (0, "", []), log)

    def test_values_that_are_not_what_they_should_be(self):
        for name, env in {
            "version": {"VERSION": "0.41.0\nBASH_ENV=$(id)"}, "no version": {"VERSION": ""}, "commit": {"SHA": "main"},
            "two commits": {"SHA": f"{SHA}\n{SHA}"}, "number": {"NUMBER": "3/../4"}, "base": {"BASE": ""},
            "action": {"ACTION": "x"},
        }.items():
            with self.subTest(name):
                code, _, log, calls = self.act(**env)
                self.assertEqual((code, calls), (1, []), log)

    def test_without_the_token_a_person_is_asked(self):
        code, output, log, calls = self.act(GH_TOKEN="")
        self.assertEqual((code, calls), (0, []), log)
        self.assertEqual(output, "attention=proven, but there is no PUBLISH_TOKEN to merge it with: "
                                 "merge https://github.com/o/r/pull/3 by hand\n")
        code, output, log, calls = self.act(ACTION="open", GH_TOKEN="")
        self.assertEqual((code, calls), (0, []), log)
        self.assertIn("open it at https://github.com/o/r/compare/main...release/floor-0.41.0?expand=1", output)

    def test_refusals(self):
        for name, answers, env in (("expired, merge", {"pull": None}, {}), ("expired, open", {"branch": None}, {"ACTION": "open"}),
                                   ("not opened", {"opened": None}, {"ACTION": "open"})):
            with self.subTest(name):
                code, output, log, _ = self.act(answers, **env)
                self.assertEqual(code, 0, log)
                self.assertTrue(output.startswith("attention="), output)
        code, _, _, _ = self.act({"merged": None})
        self.assertNotEqual(code, 0, "a refused merge is a failure, which counts")


if __name__ == "__main__":
    unittest.main()
