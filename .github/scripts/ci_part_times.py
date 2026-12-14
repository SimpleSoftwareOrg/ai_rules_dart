#!/usr/bin/env python3
"""Reports the CI jobs that grew past their time. A report, not a check: it never fails because a job is slow.

  ci_part_times.py [--hours N] [--limit MINUTES] [--repo OWNER/NAME]
  ci_part_times.py --selftest

The CI workflows are split so that each run ends in under 10 minutes. This lists the jobs whose median over the
successful runs of the last N hours is over the limit (a job that runs less than MIN_RUNS times is left out), and
per workflow the wall clock from the first job's start to the last one's end, which has waits for a runner in it,
and the longest such wait of a run by itself. Output: Markdown in $GITHUB_STEP_SUMMARY (or on
stdout), and one notice per job, which the run's page shows. What to do: cut the named job again, or move targets to a
shorter part (`targets`, `folders` or `commands` of the matrix; ci_parts_test.py checks the cut).
Needs: gh (GH_TOKEN with actions: read). One call per 100 runs of a workflow and one per 100 jobs of a run.
"""
import argparse
import datetime
import json
import os
import statistics
import subprocess
import sys

WORKFLOWS = ["dart-ci.yaml", "flutter-ci.yaml", "dart-full.yaml", "flutter-full.yaml"]
MIN_RUNS = 3
MAX_RUNS = 60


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
    """[(name, runs, median, p90)] of the jobs over the limit, longest first."""
    times = {}
    for jobs in runs_of_jobs:
        for job in jobs:
            if ran(job):
                times.setdefault(job["name"], []).append(minutes(job["started_at"], job["completed_at"]))
    rows = [(n, len(t), statistics.median(t), p90(t)) for n, t in times.items() if len(t) >= MIN_RUNS]
    return sorted((r for r in rows if r[2] > limit), key=lambda r: -r[2])


def gh(path):
    return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout)


def collect(repo, workflow, since):
    """([wall(jobs) of each run], [its jobs]) of the successful runs since then, first attempts only."""
    query = f"per_page={MAX_RUNS}&status=success&created=>={since:%Y-%m-%dT%H:%M:%SZ}"
    walls, jobs = [], []
    for run in gh(f"repos/{repo}/actions/workflows/{workflow}/runs?{query}")["workflow_runs"]:
        # A second attempt holds the jobs of the first one with their old times.
        if run["run_attempt"] != 1:
            continue
        got, page = [], 1
        while True:
            part = gh(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100&page={page}")
            got += part["jobs"]
            if not part["jobs"] or len(got) >= part["total_count"]:
                break
            page += 1
        jobs.append(got)
        if times := wall(got):
            walls.append(times)
    return walls, jobs


def selftest():
    def job(name, length, conclusion="success"):
        return {"name": name, "conclusion": conclusion, "created_at": "2026-12-14T09:58:00Z", "started_at": "2026-12-14T10:00:00Z", "completed_at": f"2026-12-14T10:{length:02}:00Z"}

    runs = [[job("a", 9), job("b", 3), job("c", 30), job("d", 59, "failure")], [job("a", 10), job("b", 4), job("c", 30)], [job("a", 11), job("b", 20)]]
    assert slow(runs, 8) == [("a", 3, 10.0, 11.0)], slow(runs, 8)
    assert slow(runs, 2) == [("a", 3, 10.0, 11.0), ("b", 3, 4.0, 20.0)], slow(runs, 2)
    assert slow([], 8) == []
    assert wall(runs[0]) == (30.0, 2.0) and wall([job("d", 5, "failure")]) is None
    assert p90([1.0]) == 1.0 and p90([float(x) for x in range(1, 11)]) == 9.0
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
    out = [f"### CI jobs over {args.limit:g} min (median of the last {args.hours:g} hours)", ""]
    for workflow in WORKFLOWS:
        walls, jobs = collect(args.repo, workflow, since)
        if not walls:
            out += [f"**{workflow}**: no successful run", ""]
            continue
        spans, waits = zip(*walls)
        out += [
            f"**{workflow}**: {len(walls)} runs (with those that skipped their jobs), first start to last end median "
            f"{statistics.median(spans):.1f}, p90 {p90(spans):.1f} min; longest wait for a runner median "
            f"{statistics.median(waits):.1f}, p90 {p90(waits):.1f} min",
            "",
        ]
        rows = slow(jobs, args.limit)
        if rows:
            out += ["| job | runs | median | p90 |", "|---|---|---|---|"]
        for name, count, median, late in rows:
            out.append(f"| {name} | {count} | {median:.1f} | {late:.1f} |")
            print(f"::notice title={workflow}::{name}: median {median:.1f} min over {count} runs, the limit is {args.limit:g}")
        out.append("")
    text = "\n".join(out)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
            handle.write(text + "\n")
    print(text)
    return None


if __name__ == "__main__":
    sys.exit(main())
