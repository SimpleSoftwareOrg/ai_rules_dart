#!/usr/bin/env python3
"""Reports the CI jobs that grew past their time. A report, not a check: it never fails because a job is slow.

  ci_part_times.py [--hours N] [--limit MINUTES] [--repo OWNER/NAME]
  ci_part_times.py --selftest

The CI workflows are split so that each run ends in under 10 minutes. This lists every job whose median over its
newest LATEST successful runs of the last N hours is over the limit, with the number of runs: a job that only the
nightly runs has one. Per workflow it also gives the wall clock from the first job's start to the last one's end, which
has waits for a runner in it, and the longest such wait of a run by itself. Only runs of this repository's own branches
count, not those of forks. A job that was renamed or split away stays listed until its runs are older than that. Output: Markdown in $GITHUB_STEP_SUMMARY (or on stdout), written workflow by workflow, and one
notice that names the worst job (GitHub shows 10 notices per step at most). What to do: cut the named job again, or move
targets to a shorter part (`targets`, `folders` or `commands` of the matrix; ci_parts_test.py checks the cut).
Needs: gh (GH_TOKEN with actions: read). One call per workflow and one per 100 jobs of a run. A call that fails three
times is left out and the report says so; the exit status is 1 only when nothing could be read.
"""
import argparse
import datetime
import json
import os
import re
import statistics
import subprocess
import sys
import time

WORKFLOWS = ["dart-ci.yaml", "flutter-ci.yaml", "dart-full.yaml", "flutter-full.yaml"]
LATEST = 5  # runs of a job that count: few, so that the times from before a split leave the median soon
MIN_RUNS = 3  # fewer are listed, but one slow run is no reason for a notice
MAX_RUNS = 60
MAX_FAILED = 3  # runs of a workflow that cannot be read before the rest of it is given up


class CallFailed(Exception):
    """A call that failed on every try; the text is what gh said."""


def clean(text):
    """A job name or an error as plain text: no workflow command, table cell, mark-up or mention can come out of it."""
    return re.sub(r"[^\w (),.:/+=-]", "?", text).replace("::", ":?")[:120]


def when(text):
    return datetime.datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)


def minutes(start, end):
    return (when(end) - when(start)).total_seconds() / 60


def ran(job):
    """Whether a job has a time worth counting: one that was skipped has none, one that failed ended early."""
    return job.get("conclusion") == "success" and bool(job.get("started_at")) and bool(job.get("completed_at"))


def p90(values):
    ordered = sorted(values)
    return ordered[max(0, -(-9 * len(ordered) // 10) - 1)]


def wall(jobs):
    """(first start to last end, longest wait of a job for its runner) of a run in minutes, None when nothing ran."""
    done = [j for j in jobs if ran(j)]
    if not done:
        return None
    span = minutes(min(j["started_at"] for j in done), max(j["completed_at"] for j in done))
    return span, max(minutes(j["created_at"], j["started_at"]) for j in done)


def slow(runs_of_jobs, limit):
    """[(name, runs, median, longest)] of the jobs over the limit, longest first. The runs come newest first."""
    times = {}
    for jobs in runs_of_jobs:
        for job in jobs:
            if ran(job):
                times.setdefault(clean(job["name"]), []).append(minutes(job["started_at"], job["completed_at"]))
    rows = [(n, len(t[:LATEST]), statistics.median(t[:LATEST]), max(t[:LATEST])) for n, t in times.items()]
    return sorted((r for r in rows if r[2] > limit), key=lambda r: -r[2])


def gh(path, run=subprocess.run, pause=time.sleep):
    why = ""
    for attempt in range(3):
        if attempt:
            pause(5 * attempt)
        try:
            return json.loads(run(["gh", "api", path], check=True, capture_output=True, text=True, timeout=60).stdout)
        except subprocess.CalledProcessError as error:
            why = (error.stderr or "").strip() or f"gh ended with {error.returncode}"
        except (subprocess.TimeoutExpired, ValueError) as error:
            why = type(error).__name__
        print(f"call {attempt + 1} of 3 failed: {clean(path)}: {clean(why)}", file=sys.stderr)
    raise CallFailed(clean(why))


def jobs_of(repo, run_id, call):
    got, page = [], 1
    while True:
        part = call(f"repos/{repo}/actions/runs/{run_id}/jobs?per_page=100&page={page}")
        got += part["jobs"]
        if not part["jobs"] or len(got) >= part["total_count"]:
            return got
        page += 1


def collect(repo, workflow, since, call=gh):
    """([wall(jobs) of each run], [its jobs], [what is missing]) of the successful runs since then, newest first."""
    query = f"per_page={MAX_RUNS}&status=success&created=>={since:%Y-%m-%dT%H:%M:%SZ}"
    listed = call(f"repos/{repo}/actions/workflows/{workflow}/runs?{query}")
    walls, jobs, missing, failed = [], [], [], 0
    if listed["total_count"] > len(listed["workflow_runs"]):
        missing.append(f"only the newest {len(listed['workflow_runs'])} of {listed['total_count']} runs were read")
    for run in listed["workflow_runs"]:
        # A second attempt holds the jobs of the first one with their old times.
        if run["run_attempt"] != 1 or (run.get("head_repository") or {}).get("full_name") != repo:
            continue
        if failed == MAX_FAILED:
            missing.append("the older runs were not read after that")
            break
        try:
            got = jobs_of(repo, run["id"], call)
        except CallFailed as error:
            failed += 1
            missing.append(f"run {run['id']} could not be read ({error})")
            continue
        jobs.append(got)
        if times := wall(got):
            walls.append(times)
    return walls, jobs, missing


def section(workflow, walls, jobs, missing, limit):
    """(Markdown lines, rows of slow()) of one workflow."""
    out, rows = [], slow(jobs, limit)
    if walls:
        spans, waits = zip(*walls)
        out += [
            f"**{workflow}**: {len(walls)} runs (with those that skipped their jobs), first start to last end median "
            f"{statistics.median(spans):.1f}, p90 {p90(spans):.1f} min; longest wait for a runner median "
            f"{statistics.median(waits):.1f}, p90 {p90(waits):.1f} min",
            "",
        ]
    else:
        out += [f"**{workflow}**: no successful run was read", ""]
    if rows:
        out += [f"| job | runs (newest {LATEST} at most) | median | longest |", "|---|---|---|---|"]
        out += [f"| {name} | {count} | {median:.1f} | {longest:.1f} |" for name, count, median, longest in rows] + [""]
    if missing:
        out += [f"Incomplete: {'; '.join(missing)}.", ""]
    return out, rows


def notice(found, limit):
    """The one notice, or None: found is [(workflow, row of slow())]."""
    if not found:
        return None
    often = [f for f in found if f[1][1] >= MIN_RUNS] or found
    workflow, (name, count, median, _) = max(often, key=lambda f: f[1][2])
    return f"::notice title=CI jobs over {limit:g} min::{len(found)} jobs, see the summary. The longest of those that run often: {name} ({workflow}), median {median:.1f} min over {count} runs"


def selftest():
    def job(name, length, conclusion="success"):
        return {"name": name, "conclusion": conclusion, "created_at": "2026-12-14T09:58:00Z", "started_at": "2026-12-14T10:00:00Z", "completed_at": f"2026-12-14T10:{length:02}:00Z"}

    runs = [[job("a", 9), job("b", 3), job("c", 30), job("d", 59, "failure")], [job("a", 10), job("b", 4), job("c", 30)], [job("a", 11), job("b", 20)]]
    assert slow(runs, 8) == [("c", 2, 30.0, 30.0), ("a", 3, 10.0, 11.0)], slow(runs, 8)
    assert slow(runs, 2) == [("c", 2, 30.0, 30.0), ("a", 3, 10.0, 11.0), ("b", 3, 4.0, 20.0)], slow(runs, 2)
    assert slow([], 8) == []
    assert wall(runs[0]) == (30.0, 2.0) and wall([job("d", 5, "failure")]) is None
    assert p90([1.0]) == 1.0 and p90([float(x) for x in range(1, 11)]) == 9.0
    # Newest first: the times from before a split leave the median.
    assert slow([[job("s", 5)]] * 3 + [[job("s", 20)]] * 9, 8) == []
    assert clean("a | b\n::error::@x `y`") == "a ? b?:?error:??x ?y?", clean("a | b\n::error::@x `y`")

    # A nightly job is listed with its one run; the notice names one that runs often.
    night = slow([[job("night", 52), job("a", 9)], [job("a", 9)], [job("a", 9)]], 8)
    assert night == [("night", 1, 52.0, 52.0), ("a", 3, 9.0, 9.0)], night
    line = notice([("w", row) for row in night], 8)
    assert "2 jobs" in line and "often: a (w)" in line and "\n" not in line and notice([], 8) is None

    def run(number, repo="o/r", attempt=1):
        return {"id": number, "run_attempt": attempt, "head_repository": {"full_name": repo}}

    def api(path):
        if "/workflows/" in path:
            return {"total_count": 9, "workflow_runs": [run(1), run(2, "fork/r"), run(3, attempt=2), run(4), run(5)]}
        if "/runs/4/" in path:
            raise CallFailed("HTTP 502")
        assert "/runs/1/" in path or "/runs/5/" in path, path
        return {"total_count": 1, "jobs": [job("a", 9)]}

    walls, jobs, missing = collect("o/r", "w", when("2026-12-14T00:00:00Z"), api)
    assert len(walls) == len(jobs) == 2 and len(missing) == 2 and "5 of 9" in missing[0] and "run 4" in missing[1], missing
    assert "Incomplete" in "\n".join(section("w", walls, jobs, missing, 8)[0])

    def broken(*_, **__):
        raise subprocess.CalledProcessError(1, "gh", stderr="HTTP 502: bad gateway")

    pauses = []
    try:
        gh("x", broken, pauses.append)
        raise AssertionError("a call that always fails did not raise")
    except CallFailed as error:
        assert "502" in str(error) and len(pauses) == 2
    print("ci_part_times: ok")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--hours", type=float, default=24)
    parser.add_argument("--limit", type=float, default=8)
    parser.add_argument("--repo", default=os.environ.get("REPO"))
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        return selftest()
    since = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=args.hours)

    def write(lines):
        text = "\n".join(lines)
        print(text)
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
                handle.write(text + "\n")

    write([f"### CI jobs over {args.limit:g} min (successful runs of the last {args.hours:g} hours)", ""])
    found, read = [], 0
    for workflow in WORKFLOWS:
        try:
            walls, jobs, missing = collect(args.repo, workflow, since)
            read += 1
        except CallFailed as error:
            write([f"**{workflow}**: its runs could not be read ({error})", ""])
            continue
        lines, rows = section(workflow, walls, jobs, missing, args.limit)
        write(lines)
        found += [(workflow, row) for row in rows]
    if line := notice(found, args.limit):
        print(line)
    return None if read else "ci_part_times: no workflow could be read"


if __name__ == "__main__":
    sys.exit(main())
