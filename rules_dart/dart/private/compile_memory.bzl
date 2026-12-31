"""The memory that whole-program Dart compiles book with Bazel.

Without a booking, Bazel counts 250 MB for each action. The booking is what it
holds against `--local_resources=memory` when it starts an action on this
machine: large compiles wait for each other, and small programs run side by
side. A booking above the whole budget still runs, once nothing else holds
memory. It limits nothing, is not part of the action key, and a remote executor
does not see it.

Measured on generated programs on Linux x86_64, SDK 3.14.5, by the number of
Dart sources (balanced 4-ary tree, about 2.8 KB/source, all code reachable;
tree RSS for commands that spawn child processes):

| Dart sources | gen_kernel_aot | gen_kernel --from-dill | dart compile exe/aot (max) | gen_snapshot | dart compile js max (-O1/-O2/-O4) | dart compile wasm -O1 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 120 MB | 74 MB | 115 MB | 30 MB | 137 MB | 164 MB |
| 500 | 230 MB | 177 MB | 210 MB | 116 MB | 289 MB | 440 MB |
| 2,000 | 492 MB | 438 MB | 490 MB | 206 MB | 762 MB | 1,336 MB |
| 6,000 | 1,164 MB | 1,128 MB | 1,176 MB | 505 MB | 2,569 MB | 3,190 MB |
| 12,000 | 2,221 MB | - | 2,283 MB | 954 MB | - | - |
| 20,000 | 3,920 MB | - | 3,821 MB | 1,574 MB | - | - |

On a denser generated program (all code reachable, polymorphic methods, about
7.2 KB/source), `gen_kernel_aot` peaked at 964 MB at 2,000 sources, 2,253 MB
at 5,000, and 4,365 MB at 10,000; `gen_kernel_aot --from-dill` peaked at
930 MB at 2,000 and 2,249 MB at 5,000; `gen_snapshot` peaked at 418 MB at
2,000, 1,541 MB at 5,000, and 5,130 MB at 10,000. `dart compile js -O2`
reached 5,271 MB at 10,000 sources before timing out at 480 s.
`dart compile wasm -O2` exceeded 7,200 MB at 6,000 sources inside `wasm-opt`
(`dart2wasm` alone was 1,429 MB).

All steps stop at 5,200 MB, near the highest `gen_snapshot` peak measured.
Small programs book 200 MB or 250 MB (at or below Bazel's 250 MB default),
so they do not wait behind each other.
"""

visibility(["//dart/..."])

# Bazel takes only a top-level function as `resource_set`, so there is one for
# each step.

def _book_200(_os, _inputs_size):
    return {"cpu": 1, "memory": 200}

def _book_250(_os, _inputs_size):
    return {"cpu": 1, "memory": 250}

def _book_300(_os, _inputs_size):
    return {"cpu": 1, "memory": 300}

def _book_400(_os, _inputs_size):
    return {"cpu": 1, "memory": 400}

def _book_550(_os, _inputs_size):
    return {"cpu": 1, "memory": 550}

def _book_800(_os, _inputs_size):
    return {"cpu": 1, "memory": 800}

def _book_1100(_os, _inputs_size):
    return {"cpu": 1, "memory": 1100}

def _book_1600(_os, _inputs_size):
    return {"cpu": 1, "memory": 1600}

def _book_2200(_os, _inputs_size):
    return {"cpu": 1, "memory": 2200}

def _book_3200(_os, _inputs_size):
    return {"cpu": 1, "memory": 3200}

def _book_4500(_os, _inputs_size):
    return {"cpu": 1, "memory": 4500}

def _book_5200(_os, _inputs_size):
    return {"cpu": 1, "memory": 5200}

_STEPS = [
    (200, _book_200),
    (250, _book_250),
    (300, _book_300),
    (400, _book_400),
    (550, _book_550),
    (800, _book_800),
    (1100, _book_1100),
    (1600, _book_1600),
    (2200, _book_2200),
    (3200, _book_3200),
    (4500, _book_4500),
]

def _pick_step(need):
    """Returns the smallest step function booking at least `need` MB, capped at 5,200 MB."""
    for memory, book in _STEPS:
        if need <= memory:
            return book
    return _book_5200

def dart_aot_resource_set(source_count):
    """The `resource_set` of a direct `gen_snapshot` compile: 100 MB and 0.1 MB per source, capped at 5,200 MB.

    Used when the isolated wrapper drives `gen_snapshot` directly.
    `dart_compile.bzl` routes `jit-snapshot` and `recorded_uses != None` (which
    runs `gen_kernel_aot --from-dill`) to `dart_compile_cli_resource_set`; it
    cannot detect non-ELF / non-Mach-O / non-PE runtime delegation in Starlark.

    Args:
        source_count: How many Dart sources the kernel was compiled from.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return _pick_step(100 + source_count // 10)

def dart_kernel_resource_set(source_count):
    """The `resource_set` of a `DartKernel` action: 120 MB and 0.2 MB per source, capped at 5,200 MB.

    `linked_kernel_action` (`gen_kernel_aot --from-dill --aot --tfa`) runs
    whole-program TFA over the linked kernel and measured within about 50 MB
    of from-sources `gen_kernel_aot`, so both share this booking.

    Args:
        source_count: How many Dart sources the kernel covers.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return _pick_step(120 + source_count // 5)

def dart_compile_cli_resource_set(source_count):
    """The `resource_set` of a `dart compile` action: 120 MB and 0.2 MB per source, capped at 5,200 MB.

    `dart compile exe` and `dart compile aot-snapshot` (and wrapper runs with
    `recorded_uses`) invoke `gen_kernel` before `gen_snapshot`, even on a
    `.dill` input, so their peak follows `gen_kernel` rather than
    `gen_snapshot`.

    Args:
        source_count: How many Dart sources the program has.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return _pick_step(120 + source_count // 5)

def dart_web_resource_set(compile_mode, source_count):
    """The `resource_set` of a `DartCompileWeb` action, capped at 5,200 MB.

    `js` books 130 MB and 0.4 MB per Dart source; `wasm` books 150 MB and
    0.5 MB per Dart source (for the default `-O1` build, which runs
    `dart2wasm` and `wasm-opt`).

    Args:
        compile_mode: `"js"` or `"wasm"`.
        source_count: How many Dart sources the application has.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    if compile_mode == "wasm":
        return _pick_step(150 + source_count // 2)
    if compile_mode == "js":
        return _pick_step(130 + source_count * 4 // 10)
    fail("dart_web_resource_set: unknown compile_mode %r (expected \"js\" or \"wasm\")" % (compile_mode,))
