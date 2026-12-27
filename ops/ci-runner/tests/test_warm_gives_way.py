"""warm_cache.sh gives way and stops itself (issue #1713): stand-ins for docker, the cache server, df and /proc."""
import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from test_scripts import OPS, PLENTY_MEM, SCRIPTS, fake_cache_curl

GB = 1048576  # in kB, as df and /proc count

# The container and its volume are files here; only `docker rm` and `docker volume rm` remove them, so a test sees
# whether the script did. `run` does what FAKE_DURING says, then lives for FAKE_SECONDS or until it is ended.
FAKE_DOCKER = r"""#!/usr/bin/env bash
w="$FAKE_WORLD"
case "$1 $2" in
    "info --format") echo "$w/docker-root" ;;
    "run --rm")
        printf '%s\n' "$@" > "$w/run-args"
        { ionice -p $$; nice; } > "$w/priority"
        for a in "$@"; do
            case "$a" in
                *:/opt/aird-cache) cache="${a%:/opt/aird-cache}" ;;
                AIRD_REPO_CACHE_SEED=*) seed="${a##*/}" ;;
            esac
        done
        mkdir -p "$cache/$seed/content_addressable/sha256"
        echo download > "$cache/$seed/content_addressable/sha256/file"
        chmod 555 "$cache/$seed/content_addressable/sha256"
        touch "$w/container" "$w/volume"
        eval "${FAKE_DURING:-}"
        sleep "${FAKE_SECONDS:-0}" &
        trap 'kill $! 2>/dev/null; exit 143' TERM
        wait
        exit "${FAKE_RC:-0}" ;;
    "inspect --format") [ -e "$w/container" ] && echo 4242 ;;
    "ps -aq") [ ! -e "$w/container" ] || echo 0123abcd ;;
    "rm -f") [ -n "${FAKE_STUCK:-}" ] || rm -f "$w/container" ;;
    "volume rm") rm -f "$w/volume" ;;
    "volume ls") case "$*" in *aird-warm-work*) [ ! -e "$w/volume" ] || echo aird-warm-work ;; esac ;;
esac
"""


class WarmGivesWayTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(subprocess.run, f"chmod -R u+w {self.tmp}; rm -rf {self.tmp}", shell=True)
        self.state, self.bin, self.world = self.tmp / "state", self.tmp / "bin", self.tmp / "world"
        for d in (self.state, self.bin, self.world, self.world / "docker-root", self.tmp / "proc" / "pressure",
                  self.tmp / "proc" / "4242", self.tmp / "cgroup" / "system.slice" / "docker-0123.scope"):
            d.mkdir(parents=True)
        (self.state / "image").write_text("aird-ci-runner:0123456789ab\n")
        (self.state / "ro-cache").mkdir()
        (self.state / "ro-cache" / "repos.1" / "content_addressable").mkdir(parents=True)
        (self.state / "ro-cache" / "repos").symlink_to("repos.1")
        (self.bin / "docker").write_text(FAKE_DOCKER)
        (self.bin / "df").write_text(
            '#!/usr/bin/env bash\nf="$FAKE_WORLD/free"\n'
            'case "$2" in */docker-root) [ -e "$f-docker" ] && f="$f-docker" ;; esac\n'
            'printf "Filesystem 1024-blocks Used Available\\nfake 0 0 %s\\n" "$(cat "$f")"\n')
        (self.bin / "docker").chmod(0o755)
        (self.bin / "df").chmod(0o755)
        fake_cache_curl(self.bin)
        self.free(500)
        self.pressure(0)
        self.written(0)
        (self.tmp / "proc" / "4242" / "cgroup").write_text("0::/system.slice/docker-0123.scope\n")

    def free(self, gb, name="free"):
        (self.world / name).write_text(f"{gb * GB}\n")

    def pressure(self, percent):
        (self.tmp / "proc" / "pressure" / "io").write_text(
            f"some avg10=0.00 avg60={percent}.00 avg300=0.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=1\n")

    def written(self, *bytes_per_disk):
        (self.tmp / "cgroup" / "system.slice" / "docker-0123.scope" / "io.stat").write_text(
            "".join(f"8:{16 * n} rbytes=1 wbytes={b} rios=1 wios=1 dbytes=999999999999 dios=0\n"
                    for n, b in enumerate(bytes_per_disk)))

    def cache(self, mode):
        (self.world / "cache").write_text(mode)

    def env(self, **extra):
        env = {"PATH": f"{self.bin}:{os.environ['PATH']}", "HOME": "/nonexistent", "FAKE_WORLD": str(self.world),
               "FAKE_CACHE": str(self.world / "cache"), "AIRD_CACHE_ENDPOINT": "192.0.2.1:47093",
               "AIRD_WARM_MEMINFO": PLENTY_MEM, "AIRD_WARM_NOW": "1200", "AIRD_SEED_MIN_FREE_MB": "0",
               "AIRD_WARM_PROC": str(self.tmp / "proc"), "AIRD_WARM_CGROUP": str(self.tmp / "cgroup"),
               "AIRD_WARM_CHECK_SECONDS": "1", "AIRD_WARM_CACHE_CHECK_SECONDS": "3600",
               "AIRD_WARM_REMOVE_WAIT_SECONDS": "0"}
        env.update(extra)
        return env

    def warm(self, ops=OPS, **extra):
        return subprocess.run([str(ops / "warm_cache.sh"), str(self.state)], env=self.env(**extra),
                              capture_output=True, text=True, timeout=120)

    def started(self):
        return (self.world / "run-args").exists()

    def assert_nothing_left(self, published=False):
        self.assertFalse((self.world / "container").exists(), "the container is still there")
        self.assertFalse((self.world / "volume").exists(), "the volume is still there")
        live = os.readlink(self.state / "ro-cache" / "repos")
        seeds = sorted(p.name for p in (self.state / "ro-cache").glob("repos.*"))
        if published:
            self.assertNotEqual(live, "repos.1")
            self.assertIn(live, seeds)
        else:
            self.assertEqual((live, seeds), ("repos.1", ["repos.1"]), "the previous seed stays, the unfinished one goes")

    def assert_stopped(self, r, rc, why):
        self.assertEqual(r.returncode, rc, r.stdout + r.stderr)
        self.assertIn("STOPPING: ", r.stderr)
        self.assertIn(why, r.stderr)
        self.assert_nothing_left()

    # 1. the cache server

    def test_nothing_starts_without_a_cache_that_takes_writes(self):
        for mode, why in (("down", "Failed to connect"), ("refuse", "refused the blob (status 8)"),
                          ("forget", "not the blob written")):
            self.cache(mode)
            r = self.warm()
            self.assertEqual(r.returncode, 69, f"{mode}: {r.stderr}")
            self.assertIn("NOT STARTED", r.stderr)
            self.assertIn(why, r.stderr)
            self.assertFalse(self.started(), mode)

    def test_a_cache_that_goes_away_ends_the_run(self):
        for mode in ("down", "refuse"):
            self.cache("ok")
            r = self.warm(FAKE_DURING=f"echo {mode} > $w/cache", FAKE_SECONDS="60", AIRD_WARM_CACHE_CHECK_SECONDS="0")
            self.assert_stopped(r, 69, "stopped taking writes")

    def test_one_missed_probe_does_not_end_the_run(self):
        r = self.warm(FAKE_DURING="echo blip > $w/cache", FAKE_SECONDS="5", AIRD_WARM_CACHE_CHECK_SECONDS="0")
        self.assertEqual((self.world / "cache").read_text(), "ok\n", "the failing probe did not happen")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assert_nothing_left(published=True)

    def test_the_container_script_of_a_warm_up_ends_when_its_cache_does_not_answer(self):
        rc, image_id = self.tmp / "bazelrc", self.tmp / "image-id"
        image_id.write_text("0123456789ab\n")
        env = {"PATH": os.environ["PATH"], "HOME": str(self.tmp), "AIRD_CACHE_MODE": "warm", "AIRD_BAZELRC": str(rc),
               "AIRD_IMAGE_ID_FILE": str(image_id), "AIRD_CACHE_ENDPOINT": "127.0.0.1:1",
               "AIRD_REPO_CACHE_SEED": str(self.tmp / "seed")}
        r = subprocess.run([str(SCRIPTS / "ci_remote_cache.sh"), "rules_dart"], env=env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 69, r.stdout + r.stderr)
        self.assertNotIn("--remote_cache=", rc.read_text())

    def test_warm_in_container_passes_that_exit_code_on(self):
        checkout = self.tmp / "checkout"
        (checkout / ".github" / "scripts").mkdir(parents=True)
        script = checkout / ".github" / "scripts" / "ci_remote_cache.sh"
        script.write_text("#!/usr/bin/env bash\nexit 69\n")
        script.chmod(0o755)
        (self.bin / "yq").write_text("#!/usr/bin/env bash\necho '- run: x --workspace=e2e/a'\n")
        (self.bin / "yq").chmod(0o755)
        r = subprocess.run([str(OPS / "warm_in_container.sh"), str(checkout), str(self.tmp / "report")],
                           env=self.env(), capture_output=True, text=True)
        self.assertEqual(r.returncode, 69, r.stdout + r.stderr)  # 1 would publish the seed

    # 2. the disk

    def test_it_does_not_start_with_too_little_free_space(self):
        for name in ("free", "free-docker"):
            self.free(500)
            self.free(89, name)
            r = self.warm()
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("SKIPPED", r.stderr)
            self.assertFalse(self.started(), name)
        (self.world / "free-docker").unlink()
        self.free(90)
        self.assertEqual(self.warm().returncode, 0)
        self.assertTrue(self.started())

    def test_it_does_not_start_while_the_disk_is_under_pressure(self):
        self.pressure(40)
        r = self.warm()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("under pressure", r.stderr)
        self.assertFalse(self.started())
        self.pressure(39)
        self.assertEqual(self.warm().returncode, 0)
        self.assertTrue(self.started())

    def test_it_stops_when_the_free_space_runs_low(self):
        for name in ("free", "free-docker"):
            self.free(500)
            r = self.warm(FAKE_DURING=f"echo {29 * GB} > $w/{name}", FAKE_SECONDS="60")
            self.assert_stopped(r, 75, "29 GB free")

    def test_it_stops_when_the_disk_stays_under_pressure(self):
        io = self.tmp / "proc" / "pressure" / "io"
        r = self.warm(FAKE_DURING=f"sed -i s/avg60=0/avg60=55/ {io}", FAKE_SECONDS="60",
                      AIRD_WARM_IO_PRESSURE_SECONDS="2")
        self.assert_stopped(r, 75, "disk pressure 55%")

    def test_a_short_spell_of_pressure_does_not_stop_it(self):
        io = self.tmp / "proc" / "pressure" / "io"
        r = self.warm(FAKE_DURING=f"sed -i s/avg60=0/avg60=55/ {io}; (sleep 1.5; sed -i s/avg60=55/avg60=0/ {io}) &",
                      FAKE_SECONDS="5", AIRD_WARM_IO_PRESSURE_SECONDS="30")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assert_nothing_left(published=True)

    def test_it_stops_when_it_has_written_too_much(self):
        # 80 GB on each of two disks: only their sum is over the limit of 150 GB.
        stat = self.tmp / "cgroup" / "system.slice" / "docker-0123.scope" / "io.stat"
        r = self.warm(FAKE_DURING=f"printf '8:0 wbytes={80 << 30}\\n8:16 wbytes={80 << 30}\\n' > {stat}",
                      FAKE_SECONDS="60")
        self.assert_stopped(r, 75, "wrote more than 150 GB")
        self.assertIn("the container wrote 160 GB", r.stdout)

    def test_writing_under_the_limit_is_reported_and_published(self):
        self.written(80 << 30, 60 << 30)
        r = self.warm(FAKE_SECONDS="3")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("the container wrote 140 GB", r.stdout)

    def test_a_bound_that_cannot_be_read_stops_the_run(self):
        (self.tmp / "proc" / "4242" / "cgroup").unlink()
        r = self.warm(FAKE_SECONDS="60", AIRD_WARM_CHECK_SECONDS="0")
        self.assert_stopped(r, 75, "cannot read what the container writes")

    def test_the_publishing_is_watched_too_and_keeps_a_seed_it_has_already_swapped_in(self):
        ops = self.tmp / "ops"
        shutil.copytree(OPS, ops, ignore=shutil.ignore_patterns("tests", "__pycache__"))
        for swap in ("", 'ln -sfn "$2" "$1/repos"\n'):
            (ops / "publish_seed.sh").write_text(
                f'#!/usr/bin/env bash\n{swap}echo {29 * GB} > "$FAKE_WORLD/free"\nexec sleep 60\n')
            self.free(500)
            r = self.warm(ops=ops)
            self.assertEqual(r.returncode, 75, r.stderr)
            self.assert_nothing_left(published=bool(swap))

    # 3. other work goes first

    def test_it_runs_with_the_lowest_priorities(self):
        r = self.warm()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.world / "priority").read_text().split(), ["idle", "19"])
        args = (self.world / "run-args").read_text()
        self.assertIn("--cpu-shares\n2\n", args)
        # Inside the container, which does not inherit the host script's class: before anything that reads or writes.
        inner = args[args.index("set -euo pipefail"):]
        self.assertLess(inner.index("ionice -c 3 -p $$"), inner.index("git clone"))

    # 4. nothing is left, however it ends

    def test_nothing_is_left_after_any_end(self):
        for rc in (0, 1, 69, 124, 125, 137):
            r = self.warm(FAKE_RC=str(rc))
            self.assertEqual(r.returncode, rc, r.stderr)
            self.assert_nothing_left(published=rc in (0, 1))
            (self.state / "ro-cache" / "repos").unlink()
            (self.state / "ro-cache" / "repos").symlink_to("repos.1")
            subprocess.run(f"chmod -R u+w {self.state}; rm -rf {self.state}/ro-cache/repos.[0-9]?*", shell=True, check=True)

    def test_nothing_is_left_after_a_signal(self):
        # TERM to the script alone, as for a unit's time limit with a docker client that does not end the container.
        for sig, rc in ((signal.SIGTERM, 143), (signal.SIGINT, 130), (signal.SIGHUP, 129)):
            p = subprocess.Popen([str(OPS / "warm_cache.sh"), str(self.state)],
                                 env=self.env(FAKE_SECONDS="60", AIRD_WARM_CHECK_SECONDS="30"),
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
            self.addCleanup(p.kill)
            for _ in range(200):
                if (self.world / "container").exists():
                    break
                time.sleep(0.05)
            self.assertTrue((self.world / "container").exists())
            p.send_signal(sig)
            self.assertEqual(p.wait(timeout=20), rc)
            self.assert_nothing_left()

    def test_a_container_that_will_not_go_is_an_error(self):
        r = self.warm(FAKE_STUCK="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("could not remove the container", r.stderr)

    def test_the_unit_removes_both_after_a_run_that_was_killed_outright(self):
        unit = (OPS / "systemd" / "aird-ci-warm.service").read_text()
        self.assertIn("ExecStopPost=-/usr/bin/docker rm -f -v aird-warm\n", unit)
        self.assertIn("ExecStopPost=-/usr/bin/docker volume rm -f aird-warm-work\n", unit)
        self.assertIn("TimeoutStopSec=10min\n", unit)
        self.assertEqual(self.warm().returncode, 0)
        self.assertIn("-v\naird-warm-work:/home/runner/work\n", (self.world / "run-args").read_text())


if __name__ == "__main__":
    unittest.main()
