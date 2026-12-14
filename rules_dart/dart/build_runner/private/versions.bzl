"""Which versions of a lock's `build_runner` and `analyzer` the runner knows."""

visibility(["//dart/..."])

# The versions `runner/shared_analysis.dart` is known to work with: it compiles
# with them, and these analyzers key what they store by content. Before adding
# an analyzer, read what `LibraryCycle`, `FileState` and `AnalysisDriver` put in
# the keys. A list and not a range, so a new version is not taken on trust.
_SHARED_BUILD_RUNNER = ["2.16.1", "2.16.2", "2.17.1"]
_SHARED_ANALYZER = ["14.1.0", "14.3.0", "14.4.0", "14.5.0", "14.6.0", "14.7.0"]

def shares_analysis(build_runner, analyzer):
    """Whether the targets a worker builds may share what the analyzer computed.

    Args:
      build_runner: The locked `build_runner` version.
      analyzer: The locked `analyzer` version.

    Returns:
      True for versions known to work. The targets of any other lock analyze
      their packages each for itself, with the same output.
    """
    return build_runner in _SHARED_BUILD_RUNNER and analyzer in _SHARED_ANALYZER
