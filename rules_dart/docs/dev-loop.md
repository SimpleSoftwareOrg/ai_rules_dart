# The dev edit loop for binaries

A `dart_binary` that compiles to a native `exe` recompiles the whole program
after any edit: about 6.8 s on a 2,000-library closure (14.5 s before
linked modules), whatever the size of the edit. The same program as a linked kernel (`compile_mode = "kernel"`)
recompiles only the edited library's module and relinks: under 1 s. A
production build still wants the `exe`.

`compile_mode = "auto"` lets one BUILD file serve both, and takes the kernel
in `fastbuild` and `dbg` by default.

## Recipe

1. Declare the binary once, with `auto`. A repo with a binary macro puts it
   there:

   ```starlark
   dart_binary(
       name = "app",
       main = "bin/app.dart",
       compile_mode = "auto",
   )
   ```

2. Nothing else is needed: the setting `--@rules_dart//dart:auto_binary_mode`
   defaults to `kernel`.

3. `bazel build //:app` and `bazel run //:app` use the kernel, except
   under `-c opt`, which keeps the `exe`. `bazel build -c opt //:app` is the
   release build whatever `.bazelrc` says. A repo or a developer that wants
   the native executable in every mode puts
   `build --@rules_dart//dart:auto_binary_mode=exe` in `.bazelrc` (or
   `.bazelrc.user`); one target sets `compile_mode = "exe"`.

The edit-loop flags (`--watchfs`, test aspects) are a separate preset, owned by
the `dart/dev.bazelrc` work (DEV-06); use it next to this setting.

## What changes and what does not

- The output is `app` (a symlink to the native launcher, with `app.dill` and
  `app.kernel_launcher.json` beside it) in a kernel build and the native `app`
  in an `exe` one; the resolved mode is also `DartCompileInfo.compile_mode`.
  `launcher = True` is implied for an `auto` binary that resolves to `kernel`:
  without it `bazel run` would try to execute the `.dill`.
- The kernel mode's refusals apply to a kernel-resolved binary: it fails at
  analysis, naming the reason, for a shape the modules cannot take
  (see ADR 0005). `split_debug_info` and `link_modules` apply to the
  exe-resolved one only.
- A run starts the VM on the kernel: it adds about 0.1 s of VM start for a
  small program and about 1 s for a 2,000-library one to every run (measured
  below).

## Debug a Dart program

A `dart_binary` run on the Dart VM (`compile_mode = "kernel"` with
`launcher = True`, an `auto` binary with the default
`auto_binary_mode = kernel` outside `-c opt`, or
`compile_mode = "jit-snapshot"`) takes VM options
as `dart run` does. Put them in the target's `vm_options` list, on the
command line with the repeatable `@rules_dart//dart:vm_options` flag, or in
the run-time `RULES_DART_VM_OPTIONS` environment variable:

```starlark
dart_binary(
    name = "server",
    main = "bin/server.dart",
    compile_mode = "kernel",
    launcher = True,
    vm_options = ["--enable-asserts"],
)
```

```shell
bazel run //:server --@rules_dart//dart:vm_options=--observe -- --port 8080
bazel run //:server --@rules_dart//dart:vm_options=--enable-vm-service=0 -- --port 8080
RULES_DART_VM_OPTIONS="--enable-asserts --observe=8080" bazel run //:server -- --port 8080
```

The options go before the `.dill` or snapshot: the target's `vm_options`
first, then each flag occurrence, then `RULES_DART_VM_OPTIONS` split on
spaces (`scope = "target"` keeps the flag out of build tools in the exec
configuration). Changing the target's `vm_options` or a flag occurrence
rewrites only the launcher's data file, not the compile. A single
`vm_options` entry or flag occurrence stays one argument even when it
contains spaces; the environment variable is space-separated.

With `--observe` the VM prints its service address:

```text
The Dart VM service is listening on http://127.0.0.1:xxxxx/xxxxxxxxxxxx=/
```

Connect DevTools to that address from another shell:

```shell
bazel run @rules_dart//dart -- devtools
```

Add `--pause-isolates-on-start` with `--enable-vm-service=0` to have the VM
wait for the debugger before `main` runs.

`compile_mode = "exe"` and `"aot-snapshot"` have no VM service, so a service
option (`--observe`, `--enable-vm-service`, `--serve-devtools` or
`--pause-isolates-*`) fails analysis with `compile_mode "exe" has no VM
service; use -c dbg or compile_mode = "kernel"` (and the matching
`"aot-snapshot"` wording). `compile_mode = "exe"` takes no `vm_options` at
all, so a non-service option there also fails analysis. Use a kernel or
`jit-snapshot` binary to debug; with the default `auto_binary_mode = kernel`,
`-c dbg` also makes an `auto` binary resolve to the kernel instead of the
`exe` that `-c opt` produces. `-c dbg` turns asserts on for compiled `exe` and
`aot-snapshot` builds; a kernel binary decides asserts at run time, so add
`--enable-asserts` to `vm_options` (or the flag or `RULES_DART_VM_OPTIONS`).
A `jit-snapshot` binary's assert mode is fixed at build time, so
`--enable-asserts` at launch cannot change it. A compiled `exe` already reads
`DART_VM_OPTIONS` itself; `RULES_DART_VM_OPTIONS` is for the rules' launchers.
The kernel and `jit-snapshot` launchers start the VM without its service
isolate unless an option such as `--observe` or `--enable-vm-service` asks for
one; the launchers then select the legacy service, which needs no service
snapshot.

## Hot reload for servers

`bazel run @rules_dart//dart:dev` builds a kernel `dart_binary`, starts the
launcher with a VM service port, and loads the new kernel into the running
process when you press `r` or, with `--watch`, when a Dart source file changes:

```shell
bazel run @rules_dart//dart:dev -- run --bazel-target=//server:app [--watch] [-- args]
```

The target must resolve to kernel mode: `compile_mode = "auto"` (which
resolves to the kernel by default in `fastbuild` and `dbg`) or
`compile_mode = "kernel"` with `launcher = True`. The tool forces kernel mode
for an `auto` target even under `-c opt` or `auto_binary_mode = exe`; a target
with `compile_mode = "exe"` fixed fails with a message naming that setting.
`aot-snapshot` and `jit-snapshot` build no reloadable kernel and fail the same
way.

The tool prints the VM service address when the program starts, and prints the
DevTools URL when the VM reports one. Keys in the terminal:

- `r` rebuilds and calls `reloadSources` with the new `.dill` as `rootLibUri`.
- `R` rebuilds, stops the program, and starts it again.
- `q` stops the program and quits, leaving no child running.

A build error is printed and the old program keeps serving. When the VM
refuses a reload, the tool prints why, stops the program, and starts it again.
On a restart the old process is stopped and awaited before the new one starts,
so its listening port is free again. `--watch` reacts only to `.dart` files
outside `.git`, `.dart_tool` and `bazel-*` directories.

Limits:

- Code in `main` does not run again after a reload, and the old program's
  global and object state stays as it was. Use `R` for a clean start.
- When the program has several isolate groups, the tool calls `reloadSources`
  for each group; if any group rejects the reload, the whole process restarts.
- The tool is for `dart_binary` programs. Flutter apps use `rules_flutter`'s
  `flutter_dev`.
- The target's own `vm_options` and `RULES_DART_VM_OPTIONS` still apply; the
  tool appends `--enable-vm-service=0` to the launcher's VM options.

## Migrating to the kernel default

The `auto_binary_mode` setting now defaults to `kernel`. Only a binary that
says `compile_mode = "auto"` changes; a `dart_binary` without it is an `exe`
as before, `dart_test` is a kernel as before, and a tool in the exec
configuration (`genrule` `tools`, `cfg = "exec"`) stays an `exe` because the
setting does not reach it. In `-c opt` an `auto` binary is the same `exe`, byte
for byte, as before.

To keep the native executable everywhere, put
`build --@rules_dart//dart:auto_binary_mode=exe` in `.bazelrc`; to keep it for
one target, set `compile_mode = "exe"` on it.

What a program or a build sees in a fastbuild or dbg `auto` binary, kernel
against `exe` (checked with `e2e/hello_world`: `audit.dart`, `audit_wrap_test`
and the commands of its `e2e.yaml`):

| Area                                                                                                          | `exe`                                                                                                                                                                                               | kernel (new default)                                                                                            |
| ------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `bazel run`, arguments (with spaces), stdin, stdout, stderr                                                   | as run                                                                                                                                                                                              | same                                                                                                            |
| Exit code                                                                                                     | the program's                                                                                                                                                                                       | same; a launcher killed by a signal exits 128+N                                                                 |
| Working directory, `data` in runfiles, `rlocation`                                                            | the runfiles tree                                                                                                                                                                                   | same; also with manifest-only runfiles (Windows)                                                                |
| `Platform.executable`, `Platform.resolvedExecutable`                                                          | the binary                                                                                                                                                                                          | the `dart` VM                                                                                                   |
| `Platform.script`                                                                                             | `app`                                                                                                                                                                                               | `app.dill`                                                                                                      |
| Re-running itself with `Platform.resolvedExecutable` or `Platform.executable` and the program's own arguments | runs the program again                                                                                                                                                                              | runs `dart` with those arguments: `dart --child` exits 64                                                       |
| Re-running itself with `Platform.resolvedExecutable` and `Platform.script`                                    | works                                                                                                                                                                                               | works                                                                                                           |
| Stack traces                                                                                                  | `file:line`                                                                                                                                                                                         | `file:line:column`; same frames                                                                                 |
| `RUNFILES_DIR` in the environment                                                                             | not set by the launcher                                                                                                                                                                             | set by the launcher                                                                                             |
| `dart:ffi`, `HOME`, no `RULES_DART_*` leak                                                                    | as run                                                                                                                                                                                              | same                                                                                                            |
| `assert`s, `dart.vm.product`                                                                                  | off, true                                                                                                                                                                                           | off, true                                                                                                       |
| A terminal: `stdin.hasTerminal`, echo, line input, escape sequences, partial lines                            | as run                                                                                                                                                                                              | same (under a pty)                                                                                              |
| Ctrl-C                                                                                                        | the program's                                                                                                                                                                                       | reaches the launcher and the VM; the launcher waits for the VM and returns its status (#139)                    |
| SIGTERM, SIGHUP to the launcher                                                                               | the program's                                                                                                                                                                                       | forwarded to the VM; no orphan (#139). Windows: a kill-on-close Job Object ends the VM with the launcher (#164) |
| CPU-bound run, 1.8 s mix of loops, sort, maps, recursion (T1 host)                                            | 1.85 s wall, 62 MB peak                                                                                                                                                                             | 1.70-1.86 s wall, 89 MB peak (loops and sort faster, recursion warm-up slower)                                  |
| Startup, hello                                                                                                | 4 ms                                                                                                                                                                                                | 112 ms (the VM's own start; the launcher adds about 4 ms)                                                       |
| Startup, 2,000-library program                                                                                | 8 ms                                                                                                                                                                                                | 1.03 s                                                                                                          |
| `dart:mirrors`                                                                                                | the build is refused (link check)                                                                                                                                                                   | builds and runs                                                                                                 |
| `split_debug_info = True`, a `dart_compile_flags` entry other than `-D`                                       | builds                                                                                                                                                                                              | analysis fails; use `compile_mode = "exe"`                                                                      |
| `launcher = False` on an `auto` binary                                                                        | n/a                                                                                                                                                                                                 | ignored: the launcher is always there (tested)                                                                  |
| `DefaultInfo.files`                                                                                           | the executable                                                                                                                                                                                      | the launcher only                                                                                               |
| Copying the output out of `bazel-bin` (`pkg_tar`, an image, `dist/`)                                          | self-contained when it uses no native libraries; with native libraries (`code_assets` or build hooks), libraries sit in runfiles — use `dart_binary_bundle` for a standalone `bin/` + `lib/` folder | not self-contained: needs the `.dill`, its JSON and the SDK; run alone, the launcher says so and names the file |
| `platform_data` cross-compile                                                                                 | an executable for the target                                                                                                                                                                        | a launcher for the target (ELF header checked) next to the `.dill`                                              |
| `genrule` tools, `cfg = "exec"`                                                                               | `exe`                                                                                                                                                                                               | `exe` (unchanged)                                                                                               |
| `-c opt`                                                                                                      | `exe`                                                                                                                                                                                               | `exe`, identical                                                                                                |

Package or ship from `-c opt`, or from a target with `compile_mode = "exe"` (via `dart_binary_bundle` when using native libraries); a
fastbuild kernel is for running in the workspace.

## Measured

Generated 2,000-library tier (500k lines), `bench run
--flows=dart.bin_auto_kernel.body.rules` with paired arms, a leaf body edit and a warm
server:

```
bench run --flows=dart.bin_auto_kernel.body.rules --runs=7 --scratch=DIR \
  --arm=kernel: --arm=exe:--@rules_dart//dart:auto_binary_mode=exe
```

| Arm                            | Median of 7 edits | Range       |
| ------------------------------ | ----------------- | ----------- |
| `exe` (`auto_binary_mode=exe`) | 6.80 s            | 6.27-7.44 s |
| `kernel` (the default)         | 0.66 s            | 0.56-0.78 s |

The paired ratio (geometric mean over 7 pairs, order alternating) is 0.094x
(0.08-0.11): 6.8 s to 0.66 s. Xeon, Bazel 9.3.0, Dart 3.14.2,
`--jobs=12`, 22 GB cap; the host load ran 10-14 during the runs.

Running the program: the native `exe` starts in 8 ms; the 2,000-library
`.dill` takes 1.03 s under `dart` to load, which is the VM-start cost named
above. A small program (hello) starts in 4 ms as an `exe` and 112 ms through
the kernel launcher.

Edit and run together, on the same program: the `exe` is 6.80 s to build plus
8 ms to start, 6.81 s; the kernel is 0.66 s to build plus 1.03 s to load, 1.69 s.
For a program that runs once per edit the kernel is four times faster end to
end; for one that runs many times per edit, the load is paid each time.

The nightly flow for the `auto` binary is `dart.bin_auto_kernel.body.rules`
(the old `dart.bin_auto.body.rules` series, an `exe`, ends at the flip);
`dart.bin_exe_link.body.rules` keeps the `exe` series going.
