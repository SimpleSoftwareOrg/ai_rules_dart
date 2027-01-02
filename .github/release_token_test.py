"""Guard: PUBLISH_TOKEN, the maintainer's token of the environment `release`, and the jobs that hold it; and the
commit that a release is built from; and that nothing from a cache gets into it.

Every process of a job can read the job's secrets. So such a job runs no action, no checkout and no script of the
repository, has no permission of its own, and takes from other jobs only values that they have checked; the one
exception is publish-to-bcr, pinned to a commit and given a checked tag. The scripts of these jobs are in the YAML,
because there is no checkout; they run here against a fake `gh`.

A release is built from the commit that its tag names, handed on as a sha. A short name does not do: actions/checkout
takes a branch before a tag, git takes a tag before a remote branch, and everybody with write access can make both.

Run: python3 .github/release_token_test.py   (needs PyYAML, bash and jq; the pre-commit hook installs PyYAML)
"""
import json
import os
import re
import shutil
import subprocess
import sys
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
  "api repos/o/r/compare/"*) f=compare ;;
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
                    self.assertNotRegex(step["run"].replace("MODULE[.]bazel", ""), r"bazel|\.sh\b|curl|\$\{\{")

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
                self.assertEqual(check["outputs"], {"tag": "${{ steps.check.outputs.tag }}", "outage": "${{ steps.check.outputs.outage }}"})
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

    def test_the_issue_gets_the_outage_of_the_floor_job(self):
        for name, job in (("dart-floor-pr.yaml", "prove"), ("dart-release.yaml", "floor-pr"), ("dart-tag.yaml", "release")):
            self.assertEqual(WORKFLOWS[name][True]["workflow_call"]["outputs"]["outage"]["value"], f"${{{{ jobs.{job}.outputs.outage }}}}")

    def test_the_issue_gets_it(self):
        for name in PUBLISH:
            outputs = WORKFLOWS[name][True]["workflow_call"].get("outputs", {})
            self.assertEqual(outputs.get("attention", {}).get("value"), "${{ jobs.token.outputs.attention }}")
            self.assertEqual(outputs.get("outage", {}).get("value"), "${{ jobs.check.outputs.outage }}")


class Act(unittest.TestCase):
    """The `act` job of dart-floor-pr.yaml: opens or merges the floor pull request."""

    def act(self, answers=None, **env):
        step = WORKFLOWS["dart-floor-pr.yaml"]["jobs"]["act"]["steps"][0]
        ref = lambda sha: {"object": {"sha": sha}}
        good = {
            "main": ref(MAIN), "branch": ref(SHA), "opened": {"html_url": "URL"}, "merged": {"message": "Merged"},
            "pull": {"state": "open", "draft": False, "base": {"ref": "main"}, "created_at": "2099-01-01T00:00:00Z",
                     "head": {"ref": BRANCH, "sha": SHA, "repo": {"full_name": "o/r"}}},
            "compare": self.change("rules_flutter/MODULE.bazel", "rules_flutter/flutter/tests/dependency_floors.json"),
        }
        good.update(answers or {})
        good = {k: v for k, v in good.items() if v is not None}
        return run_step(step, {"GH_TOKEN": "t", "ACTION": "merge", "VERSION": "0.41.0", "SHA": SHA, "NUMBER": "3",
                               "BASE": MAIN, **env}, good)

    @staticmethod
    def change(*files, commits=1, status="modified"):
        return {"ahead_by": commits, "files": [{"filename": f, "status": status} for f in files]}

    def test_a_merge_only_changes_the_files_of_the_floor(self):
        floor = "rules_flutter/MODULE.bazel"
        for name, change in {
            "a workflow": self.change(floor, ".github/workflows/dart-ci.yaml"), "a rule": self.change("rules_flutter/flutter/defs.bzl"),
            "the other module": self.change("rules_dart/MODULE.bazel"), "a like name": self.change(f"x/{floor}"),
            "a longer name": self.change(f"{floor}.lock"), "a second line": self.change(f"{floor}\n"),
            "a new file": self.change(floor, status="added"), "a renamed file": self.change(floor, status="renamed"),
            "two commits": self.change(floor, commits=2), "nothing": self.change(),
            "more than the API lists": self.change(*[floor] * 300),
        }.items():
            with self.subTest(name):
                code, output, log, calls = self.act({"compare": change})
                self.assertEqual((code, self.writes(calls)), (0, []), log)
                self.assertTrue(output.startswith("attention=not merged: https://github.com/o/r/pull/3 "), output)
        code, _, _, calls = self.act({"compare": None})
        self.assertNotEqual(code, 0)
        self.assertEqual(self.writes(calls), [])
        self.assertIn(f"repos/o/r/compare/{MAIN}...{SHA}", calls[-1]["args"])

    def test_every_file_of_the_floor_is_known(self):
        root = HERE.parent
        files = set(re.findall(r"FloorSite\(\s*'([^']+)'", (root / "rules_dart/tools/release/lib/floor.dart").read_text()))
        self.assertGreater(len(files), 3)
        listed = subprocess.run(["git", "-C", root, "grep", "-l", 'bazel_dep(name = "ai_rules_dart", version', "--",
                                 "rules_flutter/**/MODULE.bazel", "rules_flutter/MODULE.bazel"], capture_output=True, text=True, check=True)
        files.update(listed.stdout.splitlines())
        code, output, log, calls = self.act({"compare": self.change(*sorted(files))})
        self.assertEqual((code, output, len(self.writes(calls))), (0, "", 1), log)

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


class Repository(unittest.TestCase):
    """An origin with a good and an evil commit, and a checkout `job` of it."""

    RELEASE = {"dart-release.yaml": "rules_dart", "flutter-release.yaml": "rules_flutter"}

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = {"PATH": f"{self.root}/bin:{os.environ['PATH']}", "HOME": tmp.name, "GIT_CONFIG_NOSYSTEM": "1",
                    **{f"GIT_{who}_{what}": "t" for who in ("AUTHOR", "COMMITTER") for what in ("NAME", "EMAIL")}}
        (self.root / "bin").mkdir()
        (self.root / "bin/bazel").write_text(f'#!/bin/sh\necho "$PWD $*" >>{self.root}/bazel\n')
        (self.root / "bin/bazel").chmod(0o755)
        self.git("init", "-q", "--bare", "-b", "main", "origin")
        self.git("init", "-q", "-b", "main", "clone")
        for module in self.RELEASE.values():
            (self.root / "clone" / module).mkdir()
            (self.root / "clone" / module / "file").touch()
        self.git("add", "-A", cwd="clone")
        self.good = self.commit("good")
        self.evil = self.commit("evil")

    def git(self, *args, cwd="."):
        return subprocess.run(["git", *args], cwd=self.root / cwd, env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, name):
        self.git("commit", "-q", "--allow-empty", "-m", name, cwd="clone")
        return self.git("rev-parse", "HEAD", cwd="clone")

    def push(self, commit, ref):
        self.git("push", "-q", "-f", self.root / "origin", f"{commit}:{ref}", cwd="clone")

    def checkout(self, ref):
        """As actions/checkout does it for a short name or a sha (its src/ref-helper.ts)."""
        if (self.root / "job").exists():
            shutil.rmtree(self.root / "job")
        self.git("init", "-q", "job")
        remote = self.root / "origin"
        if re.fullmatch(r"[0-9a-f]{40}", ref):
            self.git("fetch", "-q", "--depth=1", remote, ref, cwd="job")
            self.git("checkout", "-q", ref, cwd="job")
            return
        self.git("fetch", "-q", "--depth=1", remote, f"+refs/heads/{ref}*:refs/remotes/origin/{ref}*",
                 f"+refs/tags/{ref}*:refs/tags/{ref}*", cwd="job")
        branch = self.git("branch", "--list", "--remote", f"origin/{ref}", cwd="job")
        self.git("checkout", "-q", "--detach", f"refs/remotes/origin/{ref}" if branch else f"refs/tags/{ref}", cwd="job")

    def bash(self, script, **env):
        """Runs it in the checkout as the runner does. Returns (passed, step output, what bazel was asked)."""
        for name in ("output", "bazel"):
            (self.root / name).write_text("")
        done = subprocess.run(["bash", "-e", "-c", script], cwd=self.root / "job", check=False, capture_output=True, text=True,
                              env={**self.env, "GITHUB_OUTPUT": f"{self.root}/output", **env})
        return done.returncode == 0, (self.root / "output").read_text(), (self.root / "bazel").read_text()

    def build(self, name, tag, sha):
        """The first command of the reusable workflow's build job, after its checkout of the tag."""
        command = WORKFLOWS[name]["jobs"]["release"]["with"]["bazel_test_command"]
        for expression, value in {"needs.gate.outputs.sha": sha, "inputs.tag_name || github.ref_name": tag}.items():
            command = command.replace("${{ " + expression + " }}", value)
        self.assertNotIn("${{", command)
        return self.bash(f"{command} --disk_cache=a --repository_cache=b")


class Commit(Repository):
    """What a release is built from, when somebody with write access makes a branch or moves the tag."""

    def test_the_build_job(self):
        for name, module in self.RELEASE.items():
            tag = f"{module}-v1.2.3"
            self.push(self.good, f"refs/tags/{tag}")
            self.checkout(tag)
            with self.subTest(name):
                passed, _, bazel = self.build(name, tag, self.good)
                self.assertTrue(passed)
                self.assertIn(f"/{module} build --nobuild //... --disk_cache=a --repository_cache=b", bazel)
                self.assertEqual(self.build(name, tag, "")[::2], (False, ""), "the gate handed on nothing")
            self.push(self.evil, f"refs/heads/{tag}")
            self.checkout(tag)
            with self.subTest(f"{name}: a branch with the name of the tag"):
                self.assertEqual(self.git("rev-parse", "HEAD", cwd="job"), self.evil)
                self.assertEqual(self.build(name, tag, self.good)[::2], (False, ""))
            self.push("", f"refs/heads/{tag}")
            self.push(self.evil, f"refs/tags/{tag}")
            self.checkout(tag)
            with self.subTest(f"{name}: the tag moved after the gate"):
                self.assertEqual(self.build(name, tag, self.good)[::2], (False, ""))

    def test_the_gate(self):
        self.push(self.good, "refs/heads/main")
        self.push(self.good, "refs/tags/x-v1.2.3")
        self.push(self.evil, "refs/heads/x-v1.2.3")
        self.push(self.evil, "refs/heads/x-v1.2.4")
        self.push(self.evil, "refs/tags/x-v1.2.5")
        self.git("clone", "-q", "origin", "job")
        for name in self.RELEASE:
            with self.subTest(name):
                gate = WORKFLOWS[name]["jobs"]["gate"]
                (step,) = [s for s in gate["steps"] if s.get("id") == "commit"]
                self.assertEqual(self.bash(step["run"], TAG="x-v1.2.3", SHA=self.good)[:2], (True, f"sha={self.good}\n"))
                for tag, sha in (("x-v1.2.3", self.evil), ("x-v1.2.3", "x-v1.2.3"), ("x-v1.2.3", ""), ("x-v1.2.4", self.evil)):
                    self.assertEqual(self.bash(step["run"], TAG=tag, SHA=sha)[:2], (False, ""), (tag, sha))
                self.assertEqual(self.bash(step["run"], TAG="x-v1.2.5", SHA=self.evil)[:2], (False, ""), "not on main")
                (proof,) = [s for s in gate["steps"] if s.get("id") == "gate"]
                self.assertEqual(proof["run"], 'bash .github/workflows/release_gate.sh "$TAG" "$SHA"')
                self.assertEqual(proof["env"]["SHA"], "${{ steps.commit.outputs.sha }}")
                self.assertEqual(gate["outputs"]["sha"], "${{ steps.commit.outputs.sha }}")

    def test_the_proof_before_the_tag(self):
        self.push(self.good, "refs/heads/main")
        self.push(self.evil, "refs/heads/topic")
        self.git("clone", "-q", "origin", "job")
        for name, module in self.RELEASE.items():
            with self.subTest(name):
                jobs = WORKFLOWS[name.replace("release", "tag")]["jobs"]
                proof, tag = jobs["proof"], jobs["tag"]
                (commit,) = [s for s in proof["steps"] if s.get("id") == "commit"]
                (gate,) = [s for s in proof["steps"] if s.get("id") == "gate"]
                good = {"GITHUB_REF": "refs/heads/main", "VERSION": "v1.2.3", "SHA": self.good}
                self.assertEqual(self.bash(commit["run"], **good)[:2], (True, f"sha={self.good}\n"))
                self.git("tag", f"{module}-v1.2.4", self.good, cwd="job")
                for change in ({"GITHUB_REF": "refs/tags/main"}, {"SHA": self.evil}, {"SHA": "main"}, {"SHA": ""}, {"VERSION": "1.2.3"}, {"VERSION": "v1.2.4"}):
                    self.assertEqual(self.bash(commit["run"], **{**good, **change})[:2], (False, ""), change)
                # One commit from the dispatch to the tag: the same output feeds the gate and the tag.
                self.assertEqual(commit["env"]["SHA"], "${{ inputs.sha || github.sha }}")
                self.assertEqual(proof["outputs"], {"sha": "${{ steps.commit.outputs.sha }}"})
                self.assertEqual(gate["env"]["SHA"], "${{ steps.commit.outputs.sha }}")
                self.assertNotIn("continue-on-error", {**proof, **gate})
                self.assertEqual(tag["needs"], "proof")
                self.assertEqual(tag["if"], "vars.RELEASES_ENABLED == 'true'")
                self.assertEqual(tag["steps"][-1]["env"]["SHA"], "${{ needs.proof.outputs.sha }}")
                self.assertNotIn("inputs.sha", json.dumps(tag))

    def test_the_temporary_tag(self):
        """Only on the commit to prove, and gone with those of older proofs once this one passed."""
        for module in self.RELEASE.values():
            self.push(self.good, f"refs/tags/other-{module}")
        self.push(self.good, "refs/heads/main")
        self.push(self.evil, "refs/heads/topic")
        # A gh that acts on the repository `origin`, and a gate that says what it was given and fails on demand.
        fake = self.root / "bin/gh"
        fake.write_text(f"""#!{sys.executable}
import os, subprocess, sys
git = lambda *a: subprocess.run(["git", "-C", "{self.root}/origin", *a], check=True, capture_output=True, text=True).stdout
args = sys.argv[2:]
method = args[args.index("-X") + 1] if "-X" in args else "GET"
fields = dict(args[i + 1].split("=", 1) for i, a in enumerate(args) if a in ("-f", "-F"))
(path,) = [a for a in args if a.startswith("repos/o/r/git/")]
path = path[len("repos/o/r/git/"):]
if path == "refs":
    git("update-ref", fields["ref"], fields["sha"], "0" * 40)
elif path.startswith("matching-refs/") and os.path.exists("{self.root}/no-list"):
    print("not refs/tags/other-rules_dart")  # an error's text
    sys.exit(1)
elif path.startswith("matching-refs/"):
    jq = args[args.index("--jq") + 1]
    names = git("for-each-ref", "--format=%(refname)", "refs/tags").split()
    body = "[" + ",".join('{{"ref":"' + n + '"}}' for n in names if n.startswith("refs/" + path[len("matching-refs/"):])) + "]"
    sys.stdout.write(subprocess.run(["jq", "-r", jq], input=body, check=True, capture_output=True, text=True).stdout)
elif method == "PATCH":
    assert fields["force"] == "true"
    git("update-ref", path, fields["sha"])
elif method == "DELETE":
    git("update-ref", "-d", path)
else:
    sys.exit("unknown call")
""")
        fake.chmod(0o755)
        for name, module in self.RELEASE.items():
            (gate,) = [s for s in WORKFLOWS[name.replace("release", "tag")]["jobs"]["proof"]["steps"] if s.get("id") == "gate"]
            mine, old = f"refs/tags/cold/{module}-{self.good}", f"refs/tags/cold/{module}-{'1' * 40}"
            others = {"refs/tags/other-rules_dart", "refs/tags/other-rules_flutter", f"refs/tags/cold/{module}-note", "refs/tags/cold/rules_x-" + "1" * 40}
            # What stands there before: nothing, the right tag, an annotated right one, one on another commit.
            for before in (None, self.good, "annotated", self.evil):
                for passes, listed in ((True, True), (False, True), (True, False)):
                    with self.subTest(name, before=before, passes=passes, listed=listed):
                        (self.root / "no-list").unlink(missing_ok=True)
                        if not listed:
                            (self.root / "no-list").touch()
                        for ref in self.git("for-each-ref", "--format=%(refname)", "refs/tags", cwd="origin").split():
                            self.git("update-ref", "-d", ref, cwd="origin")
                        for ref in (*others, old):
                            self.git("update-ref", ref, self.evil, cwd="origin")
                        if before == "annotated":
                            self.git("tag", "-a", "-m", "x", mine[len("refs/tags/"):], self.good, cwd="origin")
                        elif before:
                            self.git("update-ref", mine, before, cwd="origin")
                        shutil.rmtree(self.root / "job", ignore_errors=True)
                        self.git("clone", "-q", "origin", "job")
                        script = self.root / "job/.github/workflows/release_gate.sh"
                        script.parent.mkdir(parents=True)
                        script.write_text(f'echo "$1 $2 $(git -C {self.root}/origin rev-parse "refs/tags/$1^{{commit}}")" >>"$GITHUB_OUTPUT"\nexit {0 if passes else 1}\n')
                        passed, output, _ = self.bash(gate["run"], REPO="o/r", SHA=self.good)
                        self.assertEqual((passed, output), (passes, f"cold/{module}-{self.good} {self.good} {self.good}\n"))
                        left = set(self.git("for-each-ref", "--format=%(refname)", "refs/tags", cwd="origin").split())
                        self.assertEqual(left, others if passes and listed else others | {mine, old})

    def test_a_release_has_the_newest_one_in_it(self):
        newer = self.commit("newer")
        self.push(newer, "refs/heads/main")
        self.git("checkout", "-q", "-b", "side", self.good, cwd="clone")
        self.push(self.commit("side"), "refs/heads/side")
        for name, module in self.RELEASE.items():
            steps = WORKFLOWS[name.replace("release", "tag")]["jobs"]["tag"]["steps"]
            (order,) = [s for s in steps if s.get("id") == "order"]
            self.assertLess(steps.index(order), [s.get("id") for s in steps].index("tag"))
            self.assertEqual(order["env"], {"SHA": "${{ needs.proof.outputs.sha }}"})
            self.assertNotIn("continue-on-error", order)
            other = next(m for m in self.RELEASE.values() if m != module)
            # (tags, whether the commit `evil`, between `good` and `newer`, may be released)
            for tags, allowed in (
                ({}, True),
                ({f"{module}-v0.9.0": self.good}, True),
                ({f"{module}-v0.9.0": self.evil}, True),
                ({f"{module}-v0.9.0": newer}, False),
                ({f"{module}-v0.9.0": self.good, f"{module}-v0.10.0": newer}, False),
                ({f"{other}-v0.9.0": newer, f"{module}-v1.0.0-rc": newer, "v9.0.0": newer}, True),
                ({f"{module}-v0.9.0": self.good, f"{module}-v9.0.0": "origin/side"}, True),
            ):
                with self.subTest(name, tags=tags):
                    shutil.rmtree(self.root / "job", ignore_errors=True)
                    self.git("clone", "-q", "origin", "job")
                    for tag, at in tags.items():
                        self.git("tag", "-a", "-m", "x", tag, at, cwd="job")
                    self.assertEqual(self.bash(order["run"], SHA=self.evil)[0], allowed)

    def test_the_tools(self):
        self.push(self.good, "refs/heads/main")
        self.push(self.evil, "refs/heads/x-v1.2.3")
        for job_name, job in WORKFLOWS["prebuilt-tools.yaml"]["jobs"].items():
            with self.subTest(job_name):
                checkout, check = job["steps"][:2]
                self.assertEqual(checkout["with"]["ref"], "${{ inputs.sha }}")
                for ref, sha, want in ((self.good, self.good, True), ("x-v1.2.3", self.good, False), ("x-v1.2.3", "x-v1.2.3", False)):
                    self.checkout(ref)
                    self.assertIs(self.bash(check["run"], SHA=sha)[0], want, (ref, sha))

    def test_the_second_version_of_the_tools(self):
        root = HERE.parent
        also = re.findall(r"alsoVersion: '([^']+)'", (root / "rules_dart/tools/release/lib/tools.dart").read_text())
        default = re.findall(r'^flutter\.toolchain\(flutter_version = "([^"]+)"\)', (root / "rules_flutter/MODULE.bazel").read_text(), re.M)
        job = WORKFLOWS["prebuilt-tools.yaml"]["jobs"]["build"]
        self.assertEqual(json.loads(re.search(r"&& '(\[.*?\])'", job["strategy"]["matrix"]["version"])[1]), ["", *also])
        self.assertEqual(sorted(p.name for p in (root / "rules_flutter/tools/module_pack").iterdir() if p.is_dir()), sorted(default + also))
        self.assertNotEqual(default, also)
        # Only its jobs may fail; the default version's stop a release.
        self.assertEqual(job["continue-on-error"], "${{ inputs.rehearse || matrix.version != '' }}")

    def test_only_the_upload_of_the_web_pack_may_fail(self):
        steps = WORKFLOWS["prebuilt-tools.yaml"]["jobs"]["build"]["steps"]
        self.assertEqual([step.get("name") for step in steps if step.get("continue-on-error")], ["Upload the web pack"])
        rest, web = (step["with"] for step in steps if "actions/upload-artifact@" in step.get("uses", ""))
        directory = "${{ runner.temp }}/prebuilt-tools/"
        self.assertEqual(rest["path"].split(), (directory + "\n!" + directory + "web_pack-*.tar.gz").split())
        self.assertEqual(web["path"], directory + "web_pack-*.tar.gz")
        # `packsBeside` of the release tool finds it by this name.
        self.assertEqual(web["name"], rest["name"] + "-web_pack")

    def test_the_commit_is_handed_on(self):
        for name, module in self.RELEASE.items():
            with self.subTest(name):
                release, tag = WORKFLOWS[name], WORKFLOWS[name.replace("release", "tag")]
                self.assertIs(release[True]["workflow_call"]["inputs"].get("sha", {}).get("required"), True)
                self.assertEqual(release["jobs"]["tools"]["with"], {"module": module, "sha": "${{ inputs.sha || github.sha }}", "rehearse": False})
                self.assertIn("gate", release["jobs"]["release"]["needs"])
                self.assertEqual(tag["jobs"]["release"]["with"], {"tag_name": "${{ needs.tag.outputs.tag }}", "sha": "${{ needs.tag.outputs.sha }}"})
                self.assertIn('echo "sha=$(git rev-parse "refs/tags/$tag^{commit}")"', tag["jobs"]["tag"]["steps"][-1]["run"])

    def test_no_short_names(self):
        for name, wf in WORKFLOWS.items():
            for job in wf["jobs"].values():
                for step in job.get("steps", []):
                    if "actions/checkout@" in step.get("uses", ""):
                        self.assertNotRegex(str(step.get("with", {}).get("ref")), r"tag|ref_name", name)
        short = re.compile(r"""(?<!refs/remotes/)\borigin/(main\b|\$)|\bfetch\b[^|]*\sorigin "?(main\b|\$)|--heads\b|/commits/\$\{?TAG""")
        for path in sorted((HERE / "workflows").iterdir()):
            if path.suffix in (".yaml", ".yml", ".sh") and not path.name.endswith("_test.sh"):
                for number, line in enumerate(path.read_text().splitlines(), 1):
                    if not line.lstrip().startswith("#"):
                        self.assertNotRegex(re.sub(r'\|\| die ".*', "", line), short, f"{path.name}:{number}: write refs/... in full")


class Cache(unittest.TestCase):
    """Code of somebody with write access can run in main's cache scope, and bazelisk starts whatever it finds there."""

    RELEASE = ("auto-release", "dart-tag", "flutter-tag", "dart-release", "flutter-release", "prebuilt-tools",
               "dart-floor-pr", "dart-publish", "flutter-publish")
    # Each looked through at its pin: without inputs none of them restores anything.
    ACTIONS = {"actions/checkout", "actions/upload-artifact", "actions/download-artifact", "bazel-contrib/setup-bazel"}
    WORKFLOWS = {"bazel-contrib/.github/.github/workflows/release_ruleset.yaml", "bazel-contrib/publish-to-bcr/.github/workflows/publish.yaml"}

    def test_a_release_restores_none(self):
        for name in self.RELEASE:
            for job_name, job in WORKFLOWS[f"{name}.yaml"]["jobs"].items():
                with self.subTest(f"{name}: {job_name}"):
                    if "uses" in job:
                        called = job["uses"].split("@")[0]
                        self.assertTrue(called in self.WORKFLOWS or Path(called).stem in self.RELEASE, called)
                        if "release_ruleset" in called:
                            self.assertIs(job["with"]["mount_bazel_caches"], False)
                        continue
                    for step in job["steps"]:
                        self.assertNotRegex(step.get("run", ""), r"actions/caches|ACTIONS_(CACHE|RESULTS)_URL|--(disk|remote)_cache")
                        if "uses" not in step:
                            continue
                        self.assertIn(step["uses"].split("@")[0], self.ACTIONS)
                        if "setup-bazel" in step["uses"]:
                            self.assertRegex(step["uses"], r"@[0-9a-f]{40}$")
                            self.assertLessEqual(set(step.get("with", {})), {"module-root"})

    # What release_gate.sh takes as a cold run: the title that each workflow gives itself.
    UNCACHED = "(github.event_name == 'schedule' || inputs.uncached%s) && '%s (cold)' || ''"
    COLD = {"dart-ci": UNCACHED % ("", "Dart CI"), "dart-full": UNCACHED % ("", "Dart Full"), "flutter-ci": UNCACHED % ("", "Flutter CI"),
            "flutter-full": "inputs.legs && inputs.legs != 'all' && format('Flutter Full (partial: {0}{1})', inputs.legs, "
                            "inputs.mac && format(' for {0}', inputs.mac) || '') || "
                            + UNCACHED % (" && inputs.macos_legs != 'nightly'", "Flutter Full")}
    # Neither restores anything: looked through at what the workflows give them.
    COLD_ACTIONS = {"dart-lang/setup-dart", "actions/setup-python", "./rules_flutter/.github/actions/android-ndk",
                    "./rules_flutter/.github/actions/disk-report", "./rules_flutter/.github/actions/free-disk"}
    # False on the nightly and on an `uncached` dispatch. Further `&& <name> == '<word>'` terms (one runner OS of a
    # matrix, the output of a step) only narrow it.
    NOT_COLD = re.compile(r"""(\$\{\{ )?(runner\.environment != 'self-hosted' && )?(github\.event_name != 'schedule' && !inputs\.uncached"""
                          r"""( && [\w.']+ \|\| false|( && [\w.-]+ == '[\w-]+')+)?|github\.event_name == '(push|pull_request)'( && [^|]+)?)( \}\})?""")

    def test_a_cold_run_restores_none(self):
        for name, title in self.COLD.items():
            wf = WORKFLOWS[f"{name}.yaml"]
            self.assertEqual(wf["run-name"], "${{ " + title + " }}")
            if name == "flutter-full":  # Legs on the Mac mini, with its own caches: always a partial run.
                refusal = next(x for x in wf["jobs"]["dedupe"]["steps"] if x.get("id") == "mac")
                self.assertEqual(refusal["if"], "inputs.mac && (inputs.legs == '' || inputs.legs == 'all')")
                self.assertIn("exit 2", refusal["run"])
            for job_name, job in wf["jobs"].items():
                for step in job.get("steps", []):
                    action, given = step.get("uses", "").split("@")[0], step.get("with", {})
                    if not action or action in self.ACTIONS | self.COLD_ACTIONS and "setup-bazel" not in action:
                        continue
                    with self.subTest(f"{name}: {job_name}: {action}"):
                        if "actions/cache" in action or action.endswith("/disk-cache-save"):
                            if "save" not in action:
                                self.assertIsNotNone(self.NOT_COLD.fullmatch(step.get("if") or job.get("if", "")))
                            continue
                        if action.endswith("/disk-cache-restore"):
                            self.assertIsNotNone(self.NOT_COLD.fullmatch(str(given.get("restore"))), given)
                            continue
                        self.assertIn(action, {"bazel-contrib/setup-bazel", "j178/prek-action"})
                        self.assertIn("cache" if "prek" in action else "module-root", given)
                        for key, value in given.items():
                            if key.endswith("cache") and value is not False:
                                self.assertIsNotNone(self.NOT_COLD.fullmatch(str(value)), f"{key}: {value}")


class CacheScope(Repository):
    """A run on main measures only what is on main: its jobs can write to the cache that CI restores from."""

    # They run a pull request's commit on main by design, and only with AGENTS_ENABLED; no release job reads their cache.
    AGENTS = {"agent-review.yaml"}

    def test_perf(self):
        self.push(self.good, "refs/heads/main")
        self.push(self.evil, "refs/heads/evil")
        self.push(self.evil, "refs/tags/main")
        self.push(self.evil, "refs/tags/origin/main")
        found = set()
        for name, wf in WORKFLOWS.items():
            if "workflow_dispatch" not in wf[True]:
                continue
            for job in wf["jobs"].values():
                steps = job.get("steps", [])
                for step, after in zip(steps, [*steps[1:], {}]):
                    given = step.get("with", {})
                    if "actions/checkout@" not in step.get("uses", "") or "inputs." not in str(given.get("ref")) or name in self.AGENTS:
                        continue
                    found.add(name)
                    with self.subTest(name):
                        self.assertEqual(given["fetch-depth"], 0)
                        self.assertEqual(after.get("if"), "github.ref == 'refs/heads/main'")
                        self.assertEqual(after.get("working-directory"), given.get("path"))
                        for commit, want in ((self.good, True), (self.evil, False)):
                            if (self.root / "job").exists():
                                shutil.rmtree(self.root / "job")
                            self.git("clone", "-q", "origin", "job")
                            self.git("checkout", "-q", "--detach", commit, cwd="job")
                            self.assertIs(self.bash(after["run"])[0], want, commit)
        self.assertEqual(found, {"dart-memory-gate.yaml", "dart-perf-61k.yaml", "dart-perf-linux.yaml", "dart-perf-scale-linux.yaml",
                                 "flutter-perf-linux.yaml", "flutter-perf-macos.yaml", "perf-pair.yaml"})


if __name__ == "__main__":
    unittest.main()
