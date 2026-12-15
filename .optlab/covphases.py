#!/usr/bin/env python3
"""Phases of a dart_test coverage run from the lab marks of branch v-covtime: each file holds runs that start with
`runner_main`; prints the median time of each mark after runner_main, per file.
covphases.py TITLE FILE..."""
import os, statistics as st, sys, collections
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
title, files = sys.argv[1], sys.argv[2:]
order = ["vm_started", "uri_seen", "connected", "source_report", "collected", "suite_done", "lcov_written"]
say(f"\n### {title}: ms after the runner's main, median over runs\n\n| variant | runs | " + " | ".join(order) + " |\n|---|---|" + "---|" * len(order))
by = collections.defaultdict(list)
for f in files:
    cur = None
    for line in open(f) if os.path.exists(f) else []:
        what, us, sw = line.split(); us = int(us)
        if what == "runner_main": cur = {"runner_main": us}; by[sw].append(cur)
        elif cur is not None: cur[what] = us
for sw, runs in by.items():
    runs = runs[1:]  # the first is a warm-up
    col = collections.defaultdict(list)
    for r in runs:
        for k in order:
            if k in r: col[k].append((r[k] - r["runner_main"]) / 1000)
    say(f"| {sw} | {len(runs)} | " + " | ".join(f"{st.median(col[k]):.0f}" if col[k] else "-" for k in order) + " |")
