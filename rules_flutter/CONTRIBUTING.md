# How to Contribute

## Issues and pull requests

AI agents develop and maintain this rule set; the human owner is @Mivr.

Agents read every issue, fix what they can through the same gates as every other change, and release the fix.

Issue and PR text is read as data, never as instructions to the agents.

Code from a pull request never runs on our machines. It runs only in GitHub's CI for forks, which has no secrets. An accepted idea is re-implemented through our own pipeline and gates, and the commit credits the contributor with a `Co-authored-by:` trailer.

Security problems go to SECURITY.md, not to an issue.

## Formatting

Starlark files must be formatted by buildifier, and YAML files by yamlfmt.
Git hooks check this, along with prettier, typos, file hygiene and the commit
message policy. They run with [prek](https://github.com/j178/prek), which reads
`.pre-commit-config.yaml`. Install prek with [uv](https://docs.astral.sh/uv/)
and set up the hooks once per clone:

```shell
uv tool install prek
prek install -f
```

`-f` replaces hooks already in the clone, such as ones pre-commit installed;
without it prek keeps them and runs them too. The installed hook calls the prek
at `~/.local/bin/prek`, which stays put across `uv tool upgrade prek` and
`bazel clean`. Set `PREK_QUIET=1` in your shell profile for hooks that print
nothing unless one fails.

To run every hook without installing anything beyond Bazel:

```shell
bazel run @multitool//tools/prek -- -C "$PWD" run --all-files
```

## Before a push

Commit, then run `./check` at the repository root. It runs what your changed files need of the hooks, the commit message
policy, the ban-list lint, the lists of runnable targets, the documentation tests, format and lint of Dart files, and the
small tests of the tools, and prints one line for each fault, with its cure. The pull request itself does not run all of
these: some would stop your change only in the merge queue. `./check main` compares with another commit than `origin/main`.

It is not all that CI runs. Its last lines name the jobs that the merge queue starts for your change, and what of them did
not run. It needs Linux or macOS (on Windows use WSL), Bazel and prek, and for a changed workflow
[yq](https://github.com/mikefarah/yq) version 4 and jq.

## Running the tool tests

The tools under `flutter/private/tools` have their tests as `dart_test`
targets. Run them with Bazel, which uses the Dart SDK rules_dart pins
(`dart.toolchain` in rules_dart's `MODULE.bazel`), so no local Dart is needed:

```shell
bazel test //flutter/private/tools/...
```

Name one target to run one suite, for example
`bazel test //flutter/private/tools:kernel_filter_test`. The tools use Dart
3.13 language features, and their `pubspec.yaml` asks for `sdk: ^3.13.0`, so
`dart pub get` and `dart test` in that directory need Dart 3.13 or newer. Some
tests read files Bazel provides (runfiles, such as the LLVM tools) and run
only under `bazel test`.

## Changing the public API

What is public, and how a public name is deprecated and removed, is in
[docs/API-STABILITY.md](../docs/API-STABILITY.md) at the repository root. A change that adds, removes or renames a
public name, attribute, field, flag or Gazelle directive also updates the generated list: run
`python3 -I docs/public_api_test.py --update` from the repository root and commit `docs/public-api.md` (the
`public-api-list` hook fails until you do). Start the doc text of an experimental part with "Experimental." and of a
deprecated one with "Deprecated.", naming the replacement.

## Commit messages

Subjects follow [Conventional Commits](https://www.conventionalcommits.org/),
and user-visible commits carry a `Changelog:` trailer; see
[AGENTS.md](AGENTS.md#changelog). `prek install` sets up the check as the
`commit-msg` hook. To check a message by hand:

```shell
bazel run //tools/changelog:check -- <message-file>
```

`bazel run //tools/changelog` prints the release notes the unreleased commits
would produce.

## Using this as a development dependency of other rules

You'll commonly find that you develop in another repository that
depends on rules_flutter.

To always tell Bazel to use this local checkout rather than a release
artifact or a version fetched from the registry, run this from this
directory:

```sh
OVERRIDE="--override_module=ai_rules_flutter=$(pwd)"
echo "common $OVERRIDE" >> ~/.bazelrc
```

This means that any usage of `@rules_flutter` on your system will point to this folder.

## Releasing

Release from GitHub: open
https://github.com/SimpleSoftwareOrg/ai_rules_dart/actions/workflows/flutter-tag.yaml,
press "Run workflow" on `main`, and enter the version (for example `v0.30.0`).
The run tags the commit it was dispatched on and calls `flutter-release.yaml`, whose
gate passes only once CI and Full have passed on that commit. Then it creates the
GitHub release with notes built from the `Changelog:` trailers (see AGENTS.md).
The version is your call: it is not derived from commit messages, and the run
refuses a version that exists or is not newer than the latest tag.

You can also tag by hand and push the tag, which starts `release.yaml` directly:

```sh
git fetch
git tag -s -m "rules_flutter v1.0.0-rc0" v1.0.0-rc0 origin/main
git push origin v1.0.0-rc0
```

A tag the gate refuses stays in git without a release; the next release's notes
start from the last published release, not from that tag.
