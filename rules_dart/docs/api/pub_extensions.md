# `@rules_dart//dart/pub:extensions.bzl`

[API reference](README.md)

Module extension for declaring pub.dev package dependencies.

## Contents

- [`pub`](#pub)
- [`plan_scope_sccs`](#plan_scope_sccs)
- [`resolve_pub_packages`](#resolve_pub_packages)
- [`scc_member_entries`](#scc_member_entries)
- [`touch_scanner_runtime_label`](#touch_scanner_runtime_label)

## `pub`

*Module extension*

```starlark
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
```

Declares pub.dev package dependencies for download and use as dart_library targets. The root module wins over dependencies: its `pub.package()` pin, or the version its `from_lock` locks settle on, resolves when a dependency declares another version with `pub.package()`, with a NOTE naming the resolved version. A root lock's git entry pins like a hosted one.

### `pub.package`

Declares one pub.dev package to download and materialize as a spoke repository, pinned by version and archive hash with its pub dependencies. A `package` tag from the root module wins over `package` tags for the same package from dependencies: a dependency's different version is dropped with a NOTE naming both versions. A root lock's git entry pins like a hosted one, and a root pin never hides a same-version sha256 conflict. With `workspace_members`, the lock is a pub workspace root's lock and its members are checked (see docs/pub.md, Workspaces).

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | The pub.dev package name (also used as the repository name). |
| `sha256` | `STRING` | Yes | — | SHA256 hash of the package archive. |
| `version` | `STRING` | Yes | — | The package version to download. |
| `deps` | `STRING_LIST` | No | `[]` | Repository names of pub packages this package depends on. |
| `package_files` | `STRING_LIST` | No | `["pubspec.yaml", "LICENSE*"]` | Applies to the package this tag declares. Glob patterns for a package's non-`lib/` runtime files, emitted as the generated `dart_library`'s `data` and carried to every consumer's runfiles. Defaults to `pubspec.yaml` and `LICENSE*` at the package root. Pass a broader list (`["assets/**"]`, say) to opt in to more files, or `[]` to opt out. The emitted glob always excludes `lib/**`, `BUILD*` and `WORKSPACE*`. |

### `pub.from_lock`

Resolves a pubspec.lock file into one hub repository and its package spokes, joining the global version resolution unless isolated. A package pinned by a lock the root module reads keeps the resolved version when a dependency declares another version with `pub.package()`: the dependency's version is dropped with a NOTE naming the resolved version. A root lock's git entry pins like a hosted one, and a root pin never hides a same-version sha256 conflict.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | Repository name for the resolved packages. The name is global to the extension, not scoped to the declaring module: every `from_lock` that states it — in any module in the build — contributes to one hub holding the union of those locks, and each package is aliased once. That is what makes two modules that both call their hub the obvious thing work when a third depends on both. It also means a module can reach a package only another module's lock names, which resolves today and breaks the day that module leaves the build, so state in your own lock everything you import. Package versions are reconciled across the union — see `on_version_conflict`. |
| `lock` | `LABEL` | Yes | — | The pubspec.lock file to parse. In the root module it may not exist yet, or be empty: then the hub has no packages, and a build that uses one fails naming the command that writes the lock, `bazel run @rules_dart//dart -- pub get`. |
| `build_runner_aot` | `BOOLEAN` | No | `False` | Whether this hub's `dart_build_runner` runner compiles ahead of time (`aot-snapshot`, `True`) instead of as a JIT kernel (`False`, default). Enable for lower worker memory use when no builder in the lock requires `dart:mirrors`, which an AOT runner cannot load. |
| `hook_data` | `LABEL_STRING_DICT` | No | `{}` | Files outside a package that its build hook reads, each mapped to the package name: a source file a user define names, say (`{"//:sqlite3.c": "sqlite3"}`). Hooks run in a sandbox with only their package's files and these. |
| `hook_network` | `STRING_LIST` | No | `[]` | Packages whose build hook may use the network. A hook runs offline by default, and one that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. Listing it lets that one hook action reach the network: what it downloads is then neither pinned nor cached by Bazel, so the build is only as reproducible as the hook's own checks make it. |
| `isolated` | `BOOLEAN` | No | `False` | When True, this hub is isolated: its spokes are namespaced by the hub name (`<hub>__<pkg>`), it does not join the global registry or `on_version_conflict` resolution, and it pins the versions in its own lock. Use for standalone tools that need a different version of a package than the rest of the build. Defaults to False. |
| `on_version_conflict` | `STRING` | No | `"error"` | What to do when another lock file provides a higher version of a package. 'error' (default) fails the build. 'upgrade' accepts the higher version. Ignored for isolated hubs, which never join version resolution. |
| `package_files` | `STRING_LIST` | No | `["pubspec.yaml", "LICENSE*"]` | Applies to every package this lock materializes, including merged cycle members. Glob patterns for a package's non-`lib/` runtime files, emitted as the generated `dart_library`'s `data` and carried to every consumer's runfiles. Defaults to `pubspec.yaml` and `LICENSE*` at the package root. Pass a broader list (`["assets/**"]`, say) to opt in to more files, or `[]` to opt out. The emitted glob always excludes `lib/**`, `BUILD*` and `WORKSPACE*`. |
| `plan` | `LABEL` | No | `None` | A checked-in plan of this lock (`bazel run @rules_dart//dart/pub/plan -- write`): the dependency names and archive URL of every hosted package, as planning records them. A package the plan covers is planned with no request to its server and recorded in no lockfile; one it does not cover (a stale plan) is planned as without one. A module that ships a lock to its users ships its plan with it, so they never plan it. Unset by default. |
| `workspace_members` | `LABEL_LIST` | No | `[]` | Labels of a pub workspace's member `pubspec.yaml` files; checked at fetch time (docs/pub.md, Workspaces). Empty checks nothing. |

### `pub.project`

Names a pubspec.lock whose projects the macros of `//dart:defs.bzl` give their project defaults (README, "What a test of a project gets by default"), as a root `from_lock` lock's: its own directory, its pub workspace's members and its `path:` packages. No hub, no package and no fetch: for a lock another rule set resolves, such as rules_flutter's `flutter.pub`. A lock that a `from_lock` tag also reads names its projects once. Read in the root module only.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `lock` | `LABEL` | Yes | — | The pubspec.lock whose projects to index. |

## `plan_scope_sccs`

*Function*

```starlark
load("@rules_dart//dart/pub:extensions.bzl", "plan_scope_sccs")

plan_scope_sccs(scope_names, explicit_deps, hub_names, spoke_prefix, package_deps)
```

Plans the merges of one lock scope from its packages' dependency names.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `scope_names` | Yes | — | Every package name in scope (hosted plus explicit). |
| `explicit_deps` | Yes | — | Dict of explicit package name to user-declared deps. |
| `hub_names` | Yes | — | All hub repository names in scope. |
| `spoke_prefix` | Yes | — | The scope's spoke repo name prefix. |
| `package_deps` | Yes | — | Dict of package name to its sorted dependency names — the names planning consumes, from the lockfile facts, the server's listing or one pubspec read each. Each name is one edge: names are never rendered back into pubspec text, so quotes, newlines or colons in a name cannot split it into several. |

### Returns

`struct(members, merged, package_deps)`: `members` maps every merged
package name to its merged repository name; `merged` maps each merged
repository name to its sorted member names; `package_deps` carries the
sorted names planning used, so every repository records what was
planned for later verification against the real pubspecs. Cycles
touching an explicit `pub.package()` are left alone — that repository
is user-managed, so nothing can be merged into it, and the target cycle
fails as it does today.

## `resolve_pub_packages`

*Function*

```starlark
load("@rules_dart//dart/pub:extensions.bzl", "resolve_pub_packages")

resolve_pub_packages(package_tags, lock_tags)
```

Validates and resolves `pub.package` and `pub.from_lock` declarations.

Every `pub.package` and hosted `pub.from_lock` entry must carry a
64-lowercase-hex-digit `sha256` after trimming, even when later superseded
by version resolution or an explicit `pub.package()`. Conflicting `sha256`
values for the same package version across lock files or between
`pub.package()` and a lock file are rejected. A package listed as both a
hosted package and a git package resolves to its git checkout: the hosted
entries are ignored with a warning, so the package materialises exactly
once however the dependency cycles fall.

The root module wins over dependencies: its `pub.package()` pin, or the
version its non-isolated `pub.from_lock` locks settle on, resolves when a
non-root `pub.package()` declares another version, with an informational
NOTE naming the resolved version. A root lock's git entry pins like a
hosted one. A non-root declaration at the resolved version
with a different sha256 is an integrity conflict and fails.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_tags` | Yes | — | List of structs with `(name, version, sha256, deps)` and optionally `(is_root, module)`. Tags without `is_root` count as root. |
| `lock_tags` | Yes | — | List of structs with `(name, lock, packages, on_version_conflict, isolated)` and optionally `(is_root, module)`. |

### Returns

`struct(error, explicit, resolved, resolved_git, hub_packages, isolated_packages, isolated_git_packages, aliases, notes, warnings)`
  where `error` is an error string when any declaration is unpinned,
  malformed, or conflicting, or `None` when resolution succeeds.
  `isolated_packages` maps each isolated hub name to
  `{pkg_name: struct(version, sha256, url)}` and `isolated_git_packages`
  maps each isolated hub name to
  `{pkg_name: struct(version, url, resolved_ref, path)}`. `aliases`
  maps package name to `(version, sha256, source)` for names a root
  lock pin resolves while declarations exist: the package-named
  repository is generated as an alias to the lock spoke. `notes` holds
  one NOTE per package whose root pin overrode a different version.

## `scc_member_entries`

*Function*

```starlark
load("@rules_dart//dart/pub:extensions.bzl", "scc_member_entries")

scc_member_entries(members, hosted, git_pkgs, plans, labels)
```

Builds the merged repository's member entries for `members_json`.

Pure given the resolved packages: hosted members carry their archive
URL and hash, git members their remote, resolved ref and in-repo path,
so the merged repository fetches each member the way its spoke would.
Each entry also carries the sorted dependency names planning used for
that member, so the merged repository verifies the plan against the
real pubspecs, and the labels of the member's dependencies outside the
cycle. Nothing else of the graph: the entries change only when a member
does.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `members` | Yes | — | Sorted member package names. |
| `hosted` | Yes | — | Dict of hosted package name to `struct(version, sha256, url, package_files)`. |
| `git_pkgs` | Yes | — | Dict of git package name to `struct(version, url, resolved_ref, path, package_files)`. |
| `plans` | Yes | — | Dict of package name to its plan (`deps`, and `archive_url` for a hosted package). |
| `labels` | Yes | — | The scope's package-name-to-label map. |

### Returns

List of structs, each with `source` (`"hosted"` or `"git"`), the
coordinates the merged repository rule reads, `planned_deps`, `deps`
(labels outside the cycle), and the member's runtime
`package_files` globs.

## `touch_scanner_runtime_label`

*Function*

```starlark
load("@rules_dart//dart/pub:extensions.bzl", "touch_scanner_runtime_label")

touch_scanner_runtime_label(ctx)
```

Resolves the scanner runtime label so cold and warm lockfiles stay byte-identical.

`run_pub_archive_scans` resolves `scanner_runtime_label(ctx.os)` through
this module's repo mapping, which the lockfile records as a
`REPO_MAPPING` input — but only on evaluations that actually scan. A warm
evaluation whose facts hit for every package scans nothing, so without
this touch its recorded inputs miss that line. Resolving the same label
here, for every scope that holds hosted or git packages whether or not
anything misses the facts, records the identical input on both paths.
Label construction only: no `ctx.path` and no download, so a warm
evaluation still fetches nothing. The scanner snapshot label needs no
touch: it is a module-level `Label` in `pub_scan.bzl`, resolved at load
on every evaluation already.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The module extension context. |

### Returns

The scanner runtime label, so tests can pin that it names the same
label the scan resolves.
