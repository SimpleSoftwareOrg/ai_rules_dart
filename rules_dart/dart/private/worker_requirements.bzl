"""The persistent workers of rules_dart, by mnemonic, and what Bazel is told about each.

`//dart/tests/late_read` runs every worker of this table over Bazel's worker
protocol: a worker that is not in it cannot be registered, and one that is in it
and not in that test fails it.
"""

visibility(["//dart/..."])

_PATH_MAPPING = {"supports-path-mapping": "1"}

# Mnemonic to the requirements beside `supports-workers` and the protocol, which
# is `proto` unless said otherwise.
WORKERS = {
    "DartAnalyze": _PATH_MAPPING,
    "DartAnalyzeBig": _PATH_MAPPING,
    # Shares the worker pool of `DartAnalyze`; `DartAnalyzerSummaryBig` and
    # `DartAnalyzeBig` have pools of their own.
    "DartAnalyzerSummary": _PATH_MAPPING | {"worker-key-mnemonic": "DartAnalyze"},
    "DartAnalyzerSummaryBig": _PATH_MAPPING,
    "DartBuildRunner": {"requires-worker-protocol": "json"},
    "DartBuildRunnerOutline": {},
    # Not multiplexed: the formatter is synchronous, so one multiplex process
    # would check one target at a time, and Bazel does not apply
    # `--worker_max_instances` to multiplex pools.
    "DartFormat": _PATH_MAPPING,
    # Not multiplexed: the front end compiles one module at a time, so Bazel
    # runs as many worker processes as `--worker_max_instances` allows, each
    # with its own loaded platform and outlines.
    "DartKernel": _PATH_MAPPING,
    "DartKernelBig": _PATH_MAPPING,
    # Multiplexed: `linkOne()` is synchronous, so one worker answers up to
    # 4 concurrent link requests while sharing a single hot cache.
    "DartKernelLink": _PATH_MAPPING | {"supports-multiplex-workers": "1"},
}

def worker_requirements(mnemonic, path_mapping = True):
    """The execution requirements of a worker action.

    Args:
      mnemonic: The mnemonic of the action, one of `WORKERS`.
      path_mapping: False for a program too old for mapped paths.

    Returns:
      A fresh dict for `ctx.actions.run(execution_requirements = ...)`.
    """
    requirements = {"supports-workers": "1", "requires-worker-protocol": "proto"} | WORKERS[mnemonic]
    if not path_mapping:
        requirements.pop("supports-path-mapping")
    if "supports-multiplex-sandboxing" in requirements:
        # It would get requests side by side in a sandbox, and `WorkerSandbox` of
        # worker_protocol.dart could no longer tell when each was sent (#1770).
        fail("%s: a worker may not be both sandboxed and multiplexed" % mnemonic)
    return requirements
