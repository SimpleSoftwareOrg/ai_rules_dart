#!/usr/bin/env python3
"""Which jobs of a Dart CI or Flutter CI run have already passed with the same inputs? Those are left out.

  ci_select.py --plan FILE     in the job `changes` of a pull request or a push to main: the jobs to leave out, for $GITHUB_OUTPUT
  ci_select.py --verify FILE   in the job `conclusion`: every job that was left out has a proof that holds, else it fails
  ci_select.py --holes RUN     after a nightly run: a job that failed there although the selection left it out of a push to
                               main since the nightly before is a hole; it goes into an issue
  ci_select.py                 check (pre-commit, Dart CI): ci-inputs.json agrees with the workflows, and the planted changes

The plan and the conclusion run the copy of this script and of ci-inputs.json at the first parent of the tested commit (the
base of a pull request, the commit before a push): a change cannot choose its own checks. A nightly, a dispatch, a tag and a
cold run never select; nor does anything when the script, GitHub or git does not answer: then every job runs. Merge groups are
planned by ci_gate.py instead.

A PART is one job of a run (one entry of a matrix), named as GitHub shows it. Its INPUTS are
  - the files of the repository in its areas. `rules` in ci-inputs.json puts every path into one area, the first pattern
    that matches decides, and a path that no pattern matches is an input of every part. `parts` lists the areas of a part
    beyond `always` of its workflow. Narrow a part only with a proof: the list of the files that its job read;
  - the files of `everything` of its workflow (both CI workflows without their comments, this script and its manifest, the
    module files and Bazel settings of rules_dart, and for Flutter CI those of rules_flutter too): a change there starts every
    job of that workflow. Dart CI does not read rules_flutter (ci_scope.sh does not start it for rules_flutter alone);
  - the head of its workflow file, its own job there, and the files of .github that this job names, and those that they
    name, and so on. The jobs `changes` and `conclusion`, this script and ci-inputs.json are inputs of every part.
The FINGERPRINT is the hash of all that, worked out from the git tree. No run says what it tested.

A JOB is left out when every part of it that this kind of run has, has a PROOF: a push to main or a nightly on main, of a commit
on main's first-parent history, in which the job of the same name really ran and passed, and whose tree gives the same
fingerprint. The job must have passed on its first attempt: one that needed a re-run may be flaky. A pull request run proves nothing: it runs the workflow of its base branch, which a writer can point at a branch
of their own, and it restores caches of its own scope. A merge group run proves nothing: it runs only the jobs started by the
owners of its changed files (ci_gate.py). A dispatch, a push to another branch and a skipped job prove nothing. A proof is good for MAX_DAYS, because the runner
images and the network change without a commit. Whatever cannot be looked up or worked out runs. `keep` in ci-inputs.json
names jobs that always run on a kind of run (those that save a cache on main).
The release gate never reads any of this: it wants cold runs of the released commit (release_gate.sh).

--plan, --verify and --holes need only Python, gh and a clone with the history of main (blobs may be missing); the check
needs PyYAML.
"""
import argparse
import datetime
import fnmatch
import functools
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MANIFEST = ".github/ci-inputs.json"
SELF = (".github/ci_select.py", MANIFEST)
MAX_DAYS = 7
JOB_LISTS = 6  # so many runs that prove something are asked for their jobs, those that can prove the most first
FILES = ("dart-ci.yaml", "flutter-ci.yaml")
# The end of the `if:` of every job with parts: the selection leaves it out.
CLAUSE = "!contains(fromJSON(needs.changes.outputs.skip || '[]'), '{}')"


def digest(*values):
    return hashlib.sha256("\0".join(values).encode()).hexdigest()


class GitError(subprocess.CalledProcessError):
    """git failed; says why in git's own words, which CalledProcessError leaves out."""

    def __str__(self):
        return f"{self.stderr.decode(errors='replace').strip() or 'git said nothing'} (exit {self.returncode} of {' '.join(self.cmd)})"


class Git:
    PAUSES = (5, 20)  # seconds before the second and the third try of a download
    LIMIT = 60  # seconds for one try; the job has ten minutes

    def __init__(self, root=ROOT):
        self.root = root

    def run(self, *args, text=None, limit=None, **env):
        command = ["git", "-C", self.root, "-c", "core.quotePath=false", *args]
        pipe = subprocess.PIPE
        with subprocess.Popen(command, stdin=None if text is None else pipe, stdout=pipe, stderr=pipe, env={**os.environ, **env}, start_new_session=limit is not None) as git:
            try:
                out, words = git.communicate(None if text is None else text.encode(), limit)
            except subprocess.TimeoutExpired:
                os.killpg(git.pid, signal.SIGKILL)  # with its helpers: one that waits for the server keeps the pipes open
                out, words = git.communicate()
                raise GitError(git.wait(), command, out, f"no end within {limit} s\n".encode() + words) from None
        if git.returncode:
            raise GitError(git.returncode, command, out, words)
        return out

    def __call__(self, *args, text=None):
        return self.run(*args, text=text).decode()

    def load(self, blobs):
        """Downloads those of these blobs that a clone without blobs lacks, in one go. git itself opens a connection for each
        blob that it reads, and one of them without an answer ends the check. Raises when a blob stays missing."""
        known = self.run("cat-file", "--batch-check", text="".join(f"{blob}\n" for blob in sorted(set(blobs))), GIT_NO_LAZY_FETCH="1").decode()
        lacks = "".join(f"{line.split()[0]}\n" for line in known.splitlines() if line.endswith(" missing"))
        for pause in (*self.PAUSES, None) if lacks else ():
            try:
                self.run("-c", "fetch.negotiationAlgorithm=noop", "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--recurse-submodules=no", "--filter=blob:none", "--stdin", "origin", text=lacks, limit=self.LIMIT)
                return
            except GitError as error:
                if pause is None:
                    raise
                print(f"ci-select: {error}; trying again in {pause} s", file=sys.stderr)
                time.sleep(pause)

    @functools.lru_cache(300)
    def files(self, tree):
        """{path: "mode blob"} of a tree."""
        out = {}
        for line in self("ls-tree", "-r", "-z", tree).split("\0"):
            if line:
                meta, path = line.split("\t", 1)
                mode, _, blob = meta.split()
                out[path] = f"{mode} {blob}"
        return out

    @functools.lru_cache(None)
    def text(self, blob):
        return self.run("cat-file", "blob", blob).decode(errors="replace")


class Inputs:
    """The fingerprints, by the manifest of ONE commit for all trees that are compared."""

    def __init__(self, git, manifest):
        self.git, self.manifest = git, manifest
        self.rules = [(self.pattern(rule), area) for rule, area in manifest["rules"]]
        self.everything = {workflow: [self.pattern(rule) for rule in rules] for workflow, rules in manifest.get("everything", {}).items()}
        self.whole = functools.lru_cache(None)(self.whole)
        self.area = functools.lru_cache(None)(self.area)
        self.areas = functools.lru_cache(None)(self.areas)
        self.ci_files = functools.lru_cache(None)(self.ci_files)
        self.job_inputs = functools.lru_cache(None)(self.job_inputs)
        self.named = functools.lru_cache(None)(self.named)
        self.unclaimed = functools.lru_cache(None)(self.unclaimed)

    @staticmethod
    def pattern(rule):
        """`**` stands for any characters, `*` for any but `/`, `{w}` for one whole folder name that the area repeats."""
        out = ""
        for piece in re.split(r"(\*\*|\*|\{w\})", rule):
            out += {"**": ".*", "*": "[^/]*", "{w}": "(?P<w>[^/]+)"}.get(piece, re.escape(piece))
        return re.compile(out, re.S)

    def area(self, path):
        """The area of a path; "*", an input of every part, when no rule names it."""
        for pattern, area in self.rules:
            found = pattern.fullmatch(path)
            if found:
                return area.replace("{w}", found["w"]) if "{w}" in area else area
        return "*"

    def areas(self, tree):
        """{area: hash of its files}"""
        files = {}
        for path, blob in sorted(self.git.files(tree).items()):
            files.setdefault(self.area(path), []).append(f"{blob} {path}")
        return {area: digest(*lines) for area, lines in files.items()}

    def reads(self, workflow, part):
        own = self.manifest["parts"][workflow][part]
        return [*self.manifest["always"][workflow], *own["reads"]]

    def files_hash(self, tree, workflow, part):
        """The hash of the part's files outside .github."""
        wanted = self.reads(workflow, part)
        have = self.areas(tree)
        return digest(*(f"{area} {have[area]}" for area in sorted(have) if area == "*" or any(fnmatch.fnmatchcase(area, w) for w in wanted)))

    def ci_files(self, tree):
        """The files of .github in a tree that a job can name: {path: blob}. The workflow files are read block by block."""
        files = {p: b for p, b in self.git.files(tree).items() if re.match(r"(rules_dart/|rules_flutter/)?\.github/", p)}
        self.git.load(blob.split()[1] for blob in files.values())
        return {p: b for p, b in files.items() if not p.startswith(".github/workflows/dart-ci.") and not p.startswith(".github/workflows/flutter-ci.")}

    def named(self, tree, text, deep=True):
        """The files of .github that a text names by their file name or by the folder of their action and, with `deep`, those
        that these name. A list of paths (`name_only`) names files that its reader does not open, a workflow file only counts
        further when the text calls it."""
        files, done, todo = self.ci_files(tree), {}, [text]
        while todo:
            text = todo.pop()
            words = set(re.findall(r"[\w.-]+", text))
            for path, blob in files.items():
                parts = path.split("/")
                name = parts[parts.index("actions") + 1] if "actions" in parts[:-1] else parts[-1]
                if path in done or name not in words and not (name.endswith(".py") and re.search(rf"(import|from) {re.escape(name[:-3])}\b", text)):
                    continue
                done[path] = blob
                called = not path.startswith(".github/workflows/") or not path.endswith(".yaml") or f"uses: ./{path}" in text
                if deep and called and path not in SELF and path not in self.manifest["name_only"] and not path.endswith((".md", ".patch")):
                    todo.append(code(self.git.text(blob.split()[1])))
        return done

    def job_inputs(self, tree, workflow, job):
        """The hash of what a job takes from .github."""
        self.ci_files(tree)  # downloads what is read below
        files = self.git.files(tree)
        head, jobs = blocks(self.git.text(files[f".github/workflows/{workflow}"].split()[1]))
        # `changes` and `conclusion` run every time: what they run themselves has no effect on this job, how they decide has.
        plan = "\n".join(jobs.get(j, "") for j in ("changes", "conclusion"))
        own = "\n".join([head, with_anchors(jobs, job)])
        decides = {path: blob for path, blob in self.named(tree, plan, False).items() if re.search(r"(?<!_test)\.(sh|py)$", path)}
        scripts = {**decides, **self.named(tree, own), **self.unclaimed(tree)}
        return digest(plan, own, *(f"{blob} {path}" for path, blob in sorted(scripts.items())), *(files.get(path, "") for path in SELF))

    def unclaimed(self, tree):
        """The files of .github that no job names and that `rules` do not give to another workflow: inputs of every part."""
        claimed = set(SELF)
        for workflow in self.manifest["parts"]:
            claimed |= set(self.named(tree, self.git.text(self.git.files(tree)[f".github/workflows/{workflow}"].split()[1])))
        return {path: blob for path, blob in self.ci_files(tree).items() if path not in claimed and self.area(path) == "ci"}

    def whole(self, tree, workflow):
        """The hash of the files of `everything` of a workflow; a workflow file without its comments."""
        lines = []
        for path, blob in sorted(self.git.files(tree).items()):
            if any(p.fullmatch(path) for p in self.everything.get(workflow, [])):
                lines.append(f"{path} {digest(uncommented(self.git.text(blob.split()[1])))}" if path.startswith(".github/workflows/") else f"{blob} {path}")
        return digest(*lines)

    def fingerprint(self, tree, workflow, part):
        job = self.manifest["parts"][workflow][part]["job"]
        return digest(self.files_hash(tree, workflow, part), self.job_inputs(tree, workflow, job), self.whole(tree, workflow))


def code(text):
    """A script without its comment lines and the text at its top, which name files that it does not read."""
    text = re.sub(r'\A(#!.*\n)?"""(.|\n)*?"""', "", text)
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


def uncommented(text):
    """A workflow file without its comment lines; those inside a `run: |` stay, they may be data."""
    out, inside = [], None
    for line in text.splitlines():
        indent = len(line) - len(line.lstrip())
        if inside is not None and line.strip() and indent <= inside:
            inside = None
        if inside is None and line.lstrip().startswith("#"):
            continue
        if inside is None and re.search(r"\s[|>][-+\d]*\s*(#.*)?$", line):
            inside = indent
        out.append(line)
    return "\n".join(out)


def blocks(text):
    """The head of a workflow file and {job: its lines}, without comment lines."""
    head, _, rest = uncommented(text).partition("\njobs:\n")
    pieces = re.split(r"(?m)^  ([\w-]+):[ ]*\n", rest)
    return head, dict(zip(pieces[1::2], pieces[2::2]))


def with_anchors(jobs, job):
    """The job and every job that defines an anchor (`&x`) which it uses (`*x`)."""
    done, todo = [], [job]
    while todo:
        name = todo.pop()
        if name in done or name not in jobs:
            continue
        done.append(name)
        for alias in set(re.findall(r"(?:^|[\s\[,:-])\*([\w-]+)\s*(?:$|[,\]#])", jobs[name], re.M)):
            todo += [other for other, text in jobs.items() if re.search(rf"&{re.escape(alias)}\b", text)]
    return "\n".join(f"{name}:\n{jobs[name]}" for name in sorted(done)) or "no such job"


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


class Proofs:
    """The earlier runs of a workflow and what they prove. `api(path)` answers for repos/<repo>/actions/<path>."""

    def __init__(self, git, inputs, api, repo, workflow, now):
        self.git, self.inputs, self.api, self.repo, self.workflow, self.now = git, inputs, api, repo, workflow, now
        self.main = [line.split() for line in git("log", "--first-parent", "--max-count=600", "--format=%H %ct", "refs/remotes/origin/main").splitlines()]

    def tree(self, run):
        """The tree of the commit that a push to main or a nightly on main tested; None for any other run, which
        proves nothing. A pull request run proves nothing: it runs the workflow of its base branch, which need not be main's. A
        merge group proves nothing: it runs only the jobs started by the owners of its changed files (ci_gate.py)."""
        if run["path"] != f".github/workflows/{self.workflow}" or run["event"] not in ("push", "schedule"):
            return None
        sha = run["head_sha"]
        if run["head_branch"] != "main" or sha not in {commit for commit, _ in self.main}:
            return None
        return self.git("rev-parse", f"{sha}^{{tree}}").strip()

    def jobs(self, run):
        """{name: job} of the newest attempt."""
        out, page = {}, 1
        while True:
            answer = self.api(f"runs/{run['id']}/jobs?per_page=100&page={page}")["jobs"]
            out.update({job["name"]: job for job in answer})
            if len(answer) < 100:
                return out
            page += 1

    @staticmethod
    def passed(job):
        """A job passed on its first attempt: one that needed a re-run may be flaky, and proves nothing."""
        return bool(job) and job.get("conclusion") == "success" and job.get("run_attempt") == 1 and bool(job.get("completed_at"))

    def find(self, tree, parts, own_run=None):
        """{part: (url, age in days)} for the parts that an earlier run proves on this tree."""
        wanted = {part: self.inputs.fingerprint(tree, self.workflow, part) for part in parts}
        files = {part: self.inputs.files_hash(tree, self.workflow, part) for part in parts}
        runs = self.api(f"workflows/{self.workflow}/runs?per_page=100")["workflow_runs"]
        runs = [r for r in runs if r["id"] != own_run and self.now - MAX_DAYS * 86400 < when(r["created_at"]) < self.now]
        covers = []
        for run in runs:
            tested = self.tree(run)
            if not tested:
                continue
            same = set()
            for part in parts:
                # First the cheap half: the other one reads files of the old tree.
                if self.inputs.files_hash(tested, self.workflow, part) == files[part] and self.inputs.fingerprint(tested, self.workflow, part) == wanted[part]:
                    same.add(part)
            if same:
                covers.append((run, tested, same))
        found, useful = {}, 0
        # A run that skipped its jobs proves nothing and is not counted; at most twice as many lists are read.
        for _ in range(2 * JOB_LISTS):
            # The most parts first; of those, a nightly (which runs everything), then a push, then the newest.
            covers.sort(key=lambda c: (-len(c[2] - set(found)), c[0]["event"] != "schedule", c[0]["event"] != "push", -when(c[0]["created_at"])))
            if useful == JOB_LISTS or not covers or not covers[0][2] - set(found):
                break
            run, tested, same = covers.pop(0)
            jobs = self.jobs(run)
            before = len(found)
            for part in same - set(found):
                job = jobs.get(part)
                if self.passed(job) and when(job["completed_at"]) <= self.now:
                    found[part] = (job["html_url"], round((self.now - when(job["completed_at"])) / 86400, 1))
            useful += len(found) > before
        return found



def gh_api(path, raw=False):
    """repos/<REPO>/actions/<path>; the text itself with `raw`."""
    done = subprocess.run(["gh", "api", f"repos/{os.environ['REPO']}/actions/{path}"], check=True, capture_output=True, text=True, timeout=60)
    return done.stdout if raw else json.loads(done.stdout)


def has(only, kind):
    """Whether a run of this kind has a part that runs `only` on some kind: "main" is every kind but a pull request."""
    return only in (None, kind) or only == "main" and kind != "pull_request"


def jobs_of(inputs, workflow, kind):
    """{job id: [its parts that a run of this kind has]}, without those that `keep` makes run."""
    keep = inputs.manifest.get("keep", {}).get(workflow, {}).get(kind, [])
    out = {}
    for part, own in inputs.manifest["parts"][workflow].items():
        if has(own.get("only"), kind) and own["job"] not in keep:
            out.setdefault(own["job"], []).append(part)
    return out


def minutes_of(git, workflow):
    try:
        return {part: job["minutes"] for part, job in json.loads(git("show", "HEAD:.github/runner-slots.json"))["jobs"][workflow].items()}
    except (subprocess.CalledProcessError, ValueError, KeyError):
        return {}


def select(git, inputs, api, repo, workflow, kind, own_run, now):
    """(the job ids to leave out, {part: proof url}, {job id: its parts}) for the commit that is checked out."""
    tree = git("rev-parse", "HEAD^{tree}").strip()
    jobs = jobs_of(inputs, workflow, kind)
    found = Proofs(git, inputs, api, repo, workflow, now).find(tree, [p for parts in jobs.values() for p in parts], own_run)
    skip = sorted(job for job, parts in jobs.items() if all(p in found for p in parts))
    return skip, {p: found[p][0] for job in skip for p in jobs[job]}, jobs


def plan(workflow, root, manifest):
    """The outputs `skip` (a JSON list of job ids), `proofs` ({part: url}) and `planned` (the time of the plan, against which the
    conclusion judges the age of the proofs); the summary goes to $GITHUB_STEP_SUMMARY."""
    git = Git(root)
    inputs = Inputs(git, manifest)
    kind = os.environ["GITHUB_EVENT_NAME"]
    left = json.loads(subprocess.run(["gh", "api", "rate_limit"], check=True, capture_output=True, text=True, timeout=30).stdout)
    if left["resources"]["core"]["remaining"] < 200:
        raise RuntimeError("few API calls are left")
    now = datetime.datetime.now(datetime.timezone.utc).timestamp()
    skip, proofs, jobs = select(git, inputs, gh_api, os.environ["REPO"], workflow, kind, int(os.environ["GITHUB_RUN_ID"]), now)
    minutes = minutes_of(git, workflow)
    saved = sum(minutes.get(p, 0) for job in skip for p in jobs[job])
    total = sum(minutes.get(p, 0) for parts in jobs.values() for p in parts)
    lines = [f"### Selection: {len(skip)} of {len(jobs)} jobs left out, about {saved:.0f} of {total:.0f} job minutes", ""]
    if skip:
        lines.append("Each passed on its first attempt with the same inputs (the files it reads, its workflow text, the scripts it names) in a push to main or a nightly:")
        lines += [f"- `{job}`: {len(jobs[job])} part{'s' * (len(jobs[job]) > 1)}, proof {proofs[jobs[job][0]]}" for job in skip]
    lines.append("Every other job runs: something it reads changed since it last passed, or no run in the last {} days proves it.".format(MAX_DAYS))
    summary(lines)
    print(f"ci-select: left out {json.dumps(skip)}", file=sys.stderr)
    return {"skip": json.dumps(skip, separators=(",", ":")), "proofs": json.dumps(proofs, separators=(",", ":")), "planned": str(int(now))}


def planned(text, real=None):
    """The time of the plan, from the output `planned` of the job changes; None (now) without one. One from the future would
    let old proofs live longer."""
    real = real or datetime.datetime.now(datetime.timezone.utc).timestamp()
    return min(int(text), real) if text.isdigit() else None


def verify(workflow, root, manifest, skip, proofs, needs, api=gh_api, repo=None, now=None):
    """The problems of the jobs that were left out: each must be skipped or have passed, and each of its parts must have a proof
    that held when the plan was made (`now`, so that a proof that ages past MAX_DAYS while the run goes on, or before a re-run
    of its failed jobs, stays good): the job of that name passed on its first attempt in that run, the run proves the tree it
    tested, and that tree has the same fingerprint as this one."""
    git = Git(root)
    inputs = Inputs(git, manifest)
    repo = repo or os.environ["REPO"]
    now = now or datetime.datetime.now(datetime.timezone.utc).timestamp()
    kind = os.environ.get("GITHUB_EVENT_NAME", "pull_request")
    jobs = jobs_of(inputs, workflow, kind)
    tree = git("rev-parse", "HEAD^{tree}").strip()
    proofs_of = Proofs(git, inputs, api, repo, workflow, now)
    runs, problems = {}, []
    for job in skip:
        result = needs.get(job, {}).get("result")
        if result == "success":
            continue  # it ran after all
        if job not in jobs or result != "skipped":
            problems.append(f"{job}: left out, but it {'is no job this run can leave out' if job not in jobs else 'ended ' + str(result)}")
            continue
        for part in jobs[job]:
            found = re.fullmatch(rf"https://github\.com/{re.escape(repo)}/actions/runs/(\d+)/job/(\d+)", proofs.get(part, ""))
            if not found:
                problems.append(f"{part}: left out without a proof")
                continue
            run_id, job_id = found[1], int(found[2])
            if run_id not in runs:
                try:
                    run = api(f"runs/{run_id}")
                    tested = when(run["created_at"]) > now - MAX_DAYS * 86400 and proofs_of.tree(run)
                    listed = proofs_of.jobs(run) if tested else {}
                    runs[run_id] = (tested, listed)
                except (subprocess.SubprocessError, KeyError, ValueError) as error:
                    runs[run_id] = (None, {})
                    problems.append(f"{part}: the run {run_id} cannot be read ({str(error)[:100]})")
                    continue
            tested, listed = runs[run_id]
            done = listed.get(part) or {}
            if not tested:
                problems.append(f"{part}: the run {run_id} proves nothing (not a push to main or a nightly, or too old)")
            elif done.get("id") != job_id or not proofs_of.passed(done):
                problems.append(f"{part}: the job {job_id} is not a job of that name that passed on its first attempt in the run {run_id}")
            elif inputs.fingerprint(tested, workflow, part) != inputs.fingerprint(tree, workflow, part):
                problems.append(f"{part}: the run {run_id} tested other inputs")
    return problems


def holes(run_id, root, manifest, api=gh_api):
    """(lines, holes) for a nightly run: its failed jobs that the selection left out of a push to main after the nightly
    before."""
    git = Git(root)
    inputs = Inputs(git, manifest)
    run = api(f"runs/{run_id}")
    workflow = run["path"].split("/")[-1].split("@")[0]
    if run["event"] != "schedule" or workflow not in FILES:
        return [f"run {run_id} is no nightly of CI"], []
    proofs_of = Proofs(git, inputs, api, run["repository"]["full_name"], workflow, when(run["created_at"]))
    listed = proofs_of.jobs(run)
    parts = inputs.manifest["parts"][workflow]
    failed = {name: job for name, job in listed.items() if name in parts and job["conclusion"] in ("failure", "timed_out")}
    if not failed:
        return [f"- {workflow}: the nightly {run['html_url']} has no failed job that the selection can leave out"], []
    runs = api(f"workflows/{workflow}/runs?per_page=100&event=push&branch=main")["workflow_runs"]
    nightlies = [when(r["created_at"]) for r in api(f"workflows/{workflow}/runs?per_page=5&event=schedule")["workflow_runs"] if when(r["created_at"]) < when(run["created_at"])]
    since = max(nightlies, default=when(run["created_at"]) - 86400)
    tree = git("rev-parse", f"{run['head_sha']}^{{tree}}").strip()
    lines, found = [], []
    for push in runs:
        if not since <= when(push["created_at"]) <= when(run["created_at"]):
            continue
        changes = next((j for j in proofs_of.jobs(push).values() if j["name"].lower().startswith("changes")), None)
        log = api(f"jobs/{changes['id']}/logs", raw=True) if changes else ""
        said = re.findall(r"ci-select: left out (\[.*\])", log)
        left = set(json.loads(said[-1])) if said else set()
        for name, job in failed.items():
            if parts[name]["job"] in left:
                pushed = git("rev-parse", f"{push['head_sha']}^{{tree}}").strip()
                same = inputs.fingerprint(pushed, workflow, name) == inputs.fingerprint(tree, workflow, name)
                found.append(f"- {name}: left out of {push['html_url']} ({push['head_sha'][:9]}), failed in the nightly {job['html_url']} ({run['head_sha'][:9]})"
                             + (", WITH THE SAME INPUTS: a hole, or a flaky job" if same else "; its inputs changed in between"))
    lines.append(f"- {workflow}: {len(failed)} jobs failed in the nightly {run['html_url']}, {len(found)} of them left out of a push before")
    return lines, found


def summary(lines):
    print("\n".join(lines), file=sys.stderr)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            out.write("\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plan", choices=FILES)
    parser.add_argument("--verify", choices=FILES)
    parser.add_argument("--holes", type=int, metavar="RUN")
    parser.add_argument("--root", default=ROOT)
    parser.add_argument("--manifest")
    args = parser.parse_args()
    with open(args.manifest or os.path.join(args.root, MANIFEST), encoding="utf-8") as file:
        manifest = json.load(file)
    if args.plan:
        for name, value in plan(args.plan, args.root, manifest).items():
            print(f"{name}={value}")
        return 0
    if args.verify:
        skip, proofs, needs = (json.loads(os.environ.get(n) or d) for n, d in (("SKIP", "[]"), ("PROOFS", "{}"), ("NEEDS", "{}")))
        problems = verify(args.verify, args.root, manifest, skip, proofs, needs, now=planned(os.environ.get("PLANNED", "")))
        for problem in problems:
            print(f"::error title=Left out by mistake::{problem}")
        summary([f"Selection: {len(skip)} jobs left out, " + (f"{len(problems)} WITHOUT A PROOF THAT HOLDS" if problems else "each with a proof that holds")])
        return 1 if problems else 0
    if args.holes:
        lines, found = holes(args.holes, args.root, manifest)
        summary(["### Jobs left out by the selection that failed in the nightly", "", *lines, *found])
        if found:
            with open(os.environ.get("HOLES_FILE", os.devnull), "w", encoding="utf-8") as out:
                out.write("\n".join(found) + "\n")
        return 0
    import ci_select_test

    return ci_select_test.main()


if __name__ == "__main__":
    sys.exit(main())
