"""The memory that the steps of a release (AOT) compile book with Bazel.

Without a booking, Bazel counts 250 MB for each action. The booking is what it
holds against `--local_resources=memory` when it starts an action on this
machine: the big compiles wait for each other, and small apps run side by
side. A booking above the whole budget still runs, once nothing else holds
memory. It limits nothing, is not part of the action key, and a remote executor
does not see it.

Peaks of one process on Linux x86_64, SDK 3.13.7, by the number of Dart
sources:

| Dart sources | kernel compile | booked | gen_snapshot | booked |
| ---: | ---: | ---: | ---: | ---: |
| 849 | 525 MB | 654 MB | 170 MB | 200 MB |
| 1,761 | 795 MB | 928 MB | 258 MB | 300 MB |
| 2,083 (a real app) | 1,043 MB | 1,024 MB | 308 MB | 400 MB |
| 3,737 | 1,402 MB | 1,521 MB | 480 MB | 550 MB |
| 7,096, little of the app used | 1,560 MB | 2,528 MB | 110 MB | 1,100 MB |
| 9,741 | 2,932 MB | 3,322 MB | 1,384 MB | 1,100 MB |
| 9,741, 28% of the app used | 2,272 MB | 3,322 MB | 441 MB | 1,100 MB |
| 13,346, little of the app used | 2,806 MB | 4,403 MB | 135 MB | 1,600 MB |
| 18,709 | 5,307 MB | 6,012 MB | 4,532 MB | 2,200 MB |
| 18,709, 28% of the app used | 4,269 MB | 6,012 MB | 622 MB | 2,200 MB |
| 18,741, half the bytes | 3,153 MB | 6,022 MB | 1,767 MB | 2,200 MB |
| 22,721, little of the app used | 4,687 MB | 7,216 MB | 195 MB | 3,200 MB |

All but one are generated apps. The three with "little used" are one app at
three sizes, the highest of three runs each. The number of files is only a
stand-in: the kernel compile follows the bytes of source, gen_snapshot more the
code that the app uses, and Bazel knows neither.

The kernel compile's peak grows in a straight line, by 0.2 MB for each source
in that app and by up to 0.27 MB in an app that uses all of its code. So its
booking follows the steeper line past the largest app measured, and stops at
14,000 MB, what twice as many sources book: there a straight line is a guess.
Too low is not safe, because then Bazel starts more compiles than the memory
holds. Too high is not free either: an action that books more than the budget
waits until no other local work runs. gen_snapshot stops at 4,500 MB, near the
highest peak that was measured, because no count of it needed more.
"""

visibility(["//flutter/..."])

def aot_kernel_resource_set(_os, inputs_size):
    """What a whole-program AOT kernel compile books, by its input count.

    Args:
        _os: The execution OS name (unused).
        inputs_size: The number of the action's inputs, nearly all Dart sources.

    Returns:
        A resource dict: one CPU, and memory in MB.
    """
    return {"cpu": 1, "memory": min(400 + inputs_size * 3 // 10, 14000)}

# gen_snapshot has one input, the kernel, so its input count says nothing; the same holds for the steps of a web compile
# that read one file (`flutter_web_compile.bzl`). Bazel takes only a top-level function as `resource_set`, so there is
# one for each step.

def _book_200(_os, _inputs_size):
    return {"cpu": 1, "memory": 200}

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

def _book_6500(_os, _inputs_size):
    return {"cpu": 1, "memory": 6500}

def _book_9000(_os, _inputs_size):
    return {"cpu": 1, "memory": 9000}

def _book_13000(_os, _inputs_size):
    return {"cpu": 1, "memory": 13000}

def _book_18000(_os, _inputs_size):
    return {"cpu": 1, "memory": 18000}

_STEPS = [
    (200, _book_200),
    (300, _book_300),
    (400, _book_400),
    (550, _book_550),
    (800, _book_800),
    (1100, _book_1100),
    (1600, _book_1600),
    (2200, _book_2200),
    (3200, _book_3200),
    (4500, _book_4500),
    (6500, _book_6500),
    (9000, _book_9000),
    (13000, _book_13000),
]

def stepped_resource_set(need):
    """The `resource_set` that books one CPU and the next step above `need`, 18,000 MB at most.

    Args:
        need: The memory in MB.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    for memory, book in _STEPS:
        if need <= memory:
            return book
    return _book_18000

def gen_snapshot_resource_set(source_count):
    """The `resource_set` of a gen_snapshot run: 100 MB and 0.1 MB per source, up to the next step, 4,500 MB at most.

    Args:
        source_count: How many Dart sources the kernel was compiled from.

    Returns:
        A function for `ctx.actions.run(resource_set = ...)`.
    """
    return stepped_resource_set(min(100 + source_count // 10, 4500))
