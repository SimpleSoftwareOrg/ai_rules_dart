#!/usr/bin/env python3
"""Interrupts builds while a worker is held up, with a real Bazel (#1770).

    interrupted_worker_check.py RULES_DART WORK_DIR [CASE...]

A worker runs a request when its build is given up. The next build writes the
inputs of that request anew. Then the worker goes on, and must not keep the new
files as the ones of the old request. Bazel ends such a worker, except in a
sandbox: the rules rely on both (`WorkerSandbox` in `worker_protocol.dart`).

Each case is a set of flags. For the compiler, the linker and lint it checks:
- whether Bazel ends the worker or lets the request run on, as the case says;
- the folder the worker runs in: `execroot/<name>` only if it is no sandbox;
- that the build after both is right.

It fails also if the worker did not serve the old request after all, for then
the round proves nothing. Linux only: it reads /proc.
"""

import contextlib
import glob
import os
import shutil
import signal
import subprocess
import sys
import time

SANDBOX = ["--worker_sandboxing", "--noworker_multiplex"]
STRIP = ["--experimental_output_paths=strip"]
DYNAMIC = [
    "--internal_spawn_scheduler",
    "--dynamic_local_strategy=worker",
    "--dynamic_remote_strategy=sandboxed",
    *(f"--strategy={name}=dynamic" for name in ("DartKernel", "DartKernelLink", "DartAnalyze")),
]
# The flags of each case, and the actions whose request runs on.
ALL = ("compile", "link", "lint")
CASES = {
    "defaults": ([], ()),
    "sandbox": (["--worker_sandboxing"], ("compile", "lint")),
    "sandbox-singleplex": (SANDBOX, ALL),
    "strip": (STRIP, ALL),
    "dynamic": (DYNAMIC, ALL),
}
# The program, the mnemonic, and what Bazel says when the action starts.
ACTIONS = {
    "compile": ("module_compiler", "DartKernel", "Compiling Dart kernel module zz/a/"),
    "link": ("kernel_link", "DartKernelLink", "Linking Dart kernel"),
    "lint": ("analyzer_summary", "DartAnalyze", "Analyzing Dart sources of //zz/a:a"),
}
LIMIT = 240


def put(path, text):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "w", encoding="utf-8") as out:
        out.write(text)


def read(path):
    with open(path, "rb") as file:
        return file.read()


def wait(what, holds, seconds=60):
    end = time.monotonic() + seconds
    while not holds():
        if time.monotonic() > end:
            raise TimeoutError(what)
        time.sleep(0.02)


def kill(process, how):
    with contextlib.suppress(ProcessLookupError):
        os.kill(process, how)


def is_sandbox(folder):
    """As the workers tell it (`WorkerSandbox`)."""
    return os.path.basename(os.path.dirname(folder)) != "execroot"


def workspace(rules, folder):
    """Package v, package a that uses it, a package w alone, and programs."""
    e2e = os.path.join(rules, "e2e", "hello_world")
    module = read(os.path.join(e2e, "MODULE.bazel")).decode()
    if module.count('path = "../.."') != 1:
        raise SystemExit("e2e/hello_world/MODULE.bazel no longer overrides rules_dart by ../..")
    put(f"{folder}/MODULE.bazel", module.replace('path = "../.."', f'path = "{rules}"'))
    for name in ("MODULE.bazel.lock", ".bazelversion"):
        shutil.copy(os.path.join(e2e, name), folder)
    put(f"{folder}/BUILD.bazel", "")
    load = 'load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library")\n'
    library = 'dart_library(name = "{0}", srcs = ["lib/{0}.dart"], deps = [{1}], visibility = ["//visibility:public"])\n'
    for name in ("v", "w"):
        put(f"{folder}/zz/{name}/BUILD.bazel", load + library.format(name, ""))
    put(f"{folder}/zz/a/BUILD.bazel", load + library.format("a", '"//zz/v"'))
    put(f"{folder}/zz/a/lib/a.dart", "import 'package:v/v.dart';\n\n/// Runs.\nint run() => v() + mark.length;\n\n/// Marks.\nconst String shown = 'in a $mark';\n")
    put(f"{folder}/zz/BUILD.bazel", load + 'dart_binary(name = "app", main = "app.dart", compile_mode = "kernel", deps = ["//zz/a", "//zz/v"])\n' + "".join(f'dart_binary(name = "only_{name}", main = "only_{name}.dart", compile_mode = "kernel", deps = ["//zz/{name}"])\n' for name in "vw"))
    for name in "vw":
        put(f"{folder}/zz/only_{name}.dart", f"import 'package:{name}/{name}.dart';\n\nvoid main() {{\n  print({name}());\n}}\n")
    put(f"{folder}/zz/app.dart", "import 'package:a/a.dart';\nimport 'package:v/v.dart';\n\nvoid main() {\n  print(shown);\n  print('$v ${mark.length}');\n}\n")


class Rounds:
    def __init__(self, folder, flags):
        self.folder = folder
        self.base = f"{folder}-base"
        timing = [f"--worker_extra_flag={name}=--worker-timing" for _, name, _ in ACTIONS.values()]
        self.flags = ["--color=no", "--curses=no", "--show_progress_rate_limit=0", "--disk_cache=", *timing, *flags]

    def start(self, action, target=None):
        """Builds up to package a, or [target]."""
        target = target or ("//zz/a" if action == "lint" else "//zz:app")
        lint = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--output_groups=dart_analyze"] if action == "lint" else []
        log = open(f"{self.base}.log", "wb")
        command = [os.environ.get("BAZEL", "bazel"), f"--output_base={self.base}", "--max_idle_secs=120", "build", *self.flags, *lint, target]
        # A group of its own, as in a terminal: `bazel` may be a launcher that does
        # not hand SIGINT on. A background shell ignores it, and hands that on.
        self.running = subprocess.Popen(command, cwd=self.folder, stdout=log, stderr=log, start_new_session=True, preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
        return self.running

    def log(self):
        return read(f"{self.base}.log").decode(errors="replace")

    def build(self, action):
        return self.start(action).wait(timeout=LIMIT)

    def prepare(self, action, target):
        if self.start(action, target).wait(timeout=LIMIT):
            raise AssertionError(f"{target} does not build:\n{self.log()[-3000:]}")

    def children(self):
        """The processes of the server: number and command."""
        server = read(f"{self.base}/server/server.pid.txt").decode().strip()
        listed = subprocess.run(["ps", "-eo", "pid=,ppid=,stat=,args="], capture_output=True, text=True, check=True).stdout
        rows = [line.split(None, 3) for line in listed.splitlines()]
        return [(int(row[0]), row[3]) for row in rows if row[1] == server and not row[2].startswith("Z")]

    def workers(self, action):
        program, name, _ = ACTIONS[action]
        found = []
        for pid, command in self.children():
            if program in command and "--persistent_worker" in command and f"-{name}.log" in os.readlink(f"/proc/{pid}/fd/2"):
                found.append(pid)
        return found

    def write(self, action, version, number):
        """Lint must find an error in the first version and none in the second."""
        value = f"'{number}'.length" if action != "lint" or version == "B" else f"'{number}'"
        kind = "String" if action == "lint" and version == "A" else "int"
        put(f"{self.folder}/zz/v/lib/v.dart", f"/// Counts.\n{kind} v() => {value};\n\n/// Marks.\nconst String mark = 'mark-{version}{number}.';\n")

    def problem(self, action, version, number, code):
        """What is wrong with the build of a version that ended with [code]."""
        if action == "lint":
            finds = "return_of_invalid_type" in self.log()
            if (code != 0) != (version == "A") or finds != (version == "A"):
                return f"lint ends with {code} for version {version}"
            return None
        if code != 0:
            return f"the build fails:\n{self.log()[-3000:]}"
        where = "zz/a/a.kmod/**/*.dill" if action == "compile" else "zz/app.dill"
        text = b"".join(read(file) for file in glob.glob(f"{self.folder}/bazel-bin/{where}", recursive=True))
        other = "B" if version == "A" else "A"
        if f"mark-{version}{number}.".encode() not in text or f"mark-{other}{number}.".encode() in text:
            return f"the output does not hold version {version} alone"
        return None

    def round(self, action, number, runs_on):
        """One interrupt. Returns the folder of the worker."""
        _, _, says = ACTIONS[action]
        # Only a is left for the worker when it is held, and it has not made v: it
        # would keep what it made. So v is made, and then w by a new worker.
        self.write(action, "A", number)
        if action != "link":
            self.prepare(action, "//zz:only_v")
            for worker in self.workers(action):
                kill(worker, signal.SIGKILL)
            put(f"{self.folder}/zz/w/lib/w.dart", f"/// Counts.\nint w() => {number};\n")
            self.prepare(action, "//zz/w" if action == "lint" else "//zz:only_w")
        held = self.workers(action)
        if runs_on:
            # With dynamic execution, summaries have a worker of their own outside.
            held.sort(key=lambda worker: not is_sandbox(os.readlink(f"/proc/{worker}/cwd")))
        if not held:
            raise AssertionError(f"no worker of the {action}, this proves nothing:\n{self.log()[-1500:]}\n{self.children()}")
        for other in held[1:]:
            kill(other, signal.SIGKILL)
        held = held[0]
        folder = os.readlink(f"/proc/{held}/cwd")
        log = os.readlink(f"/proc/{held}/fd/2")
        os.kill(held, signal.SIGSTOP)
        try:
            before = read(log).count(b": timing ")
            given_up = self.start(action)
            wait(f"no start of the {action}", lambda: says in self.log() or given_up.poll() is not None)
            time.sleep(1)
            # With dynamic execution, it may have ended with the other try.
            if given_up.poll() is None:
                os.killpg(given_up.pid, signal.SIGINT)
            if not runs_on:
                # Bazel waits for the worker that it ends.
                time.sleep(1)
                kill(held, signal.SIGCONT)
            given_up.wait(timeout=60)
            self.write(action, "B", number)
            code = self.build(action)
            problem = self.problem(action, "B", number, code)
            if problem:
                raise AssertionError(f"the build after the interrupt: {problem}")
        finally:
            kill(held, signal.SIGCONT)
        served = lambda: os.path.exists(log) and read(log).count(b": timing ") > before
        if runs_on:
            wait("the worker did not serve the request that was given up: this proves nothing", served)
        else:
            wait("Bazel used a worker again whose request it gave up", lambda: held not in self.workers(action))
        for other in self.workers(action):
            if other != held:
                kill(other, signal.SIGKILL)
        time.sleep(0.2)
        self.write(action, "A", number)
        problem = self.problem(action, "A", number, self.build(action))
        if problem:
            raise AssertionError(f"after a request that was given up: {problem}")
        if runs_on and held not in self.workers(action):
            raise AssertionError("the worker is gone: this proves nothing")
        return folder


def main(arguments):
    rules, work, *names = arguments
    rules, work = os.path.abspath(rules), os.path.abspath(work)
    failed = False
    for name in names or CASES:
        flags, runs_on = CASES[name]
        folder = f"{work}/{name}"
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(folder)
        workspace(rules, folder)
        rounds = Rounds(folder, flags)
        for action in ACTIONS:
            try:
                rounds.write(action, "B", 0)
                code = rounds.build(action)
                if code:
                    raise AssertionError(f"the first build ends with {code}:\n{rounds.log()[-3000:]}")
                for number in (1, 2):
                    where = rounds.round(action, number, action in runs_on)
                    if is_sandbox(where) != (action in runs_on):
                        raise AssertionError(f"the worker runs in {where}")
                what = "runs on" if action in runs_on else "ends with its request"
                print(f"ok    {name}, {action}: the worker {what}; folder {where.removeprefix(rounds.base)}", flush=True)
            except (AssertionError, TimeoutError, subprocess.SubprocessError, OSError, IndexError) as error:
                failed = True
                print(f"WRONG {name}, {action}: {error!r}\n{rounds.log()[-1500:]}\n{rounds.children()}", flush=True)
                if rounds.running.poll() is None:
                    os.killpg(rounds.running.pid, signal.SIGKILL)
        subprocess.run([os.environ.get("BAZEL", "bazel"), f"--output_base={rounds.base}", "shutdown"], cwd=folder, check=False)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
