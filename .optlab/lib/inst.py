"""inst.py RUNTIME_REPO ROUNDS NAME=APK:PACKAGE ...: on one cold-booted emulator (the AVD the integration-test launcher writes),
`adb install -r` and `am start -W` of each APK in turn, ROUNDS times, alternating; medians."""
import os, re, shutil, signal, subprocess as sp, sys, time
repo = os.path.realpath(sys.argv[1]); sdk = repo + "/sdk"; d = os.environ["RUNNER_TEMP"] + "/emu1"
src = os.environ["BASE"] + "/rules_flutter/flutter/private/tools/flutter_integration_test_android.dart"
text = open(src).read(); cfg = text[text.index("String buildAndroidAvdConfigContent"):]; cfg = cfg[cfg.index("}) =>") + 5:cfg.index(";\n")]
cfg = "\n".join(re.findall(r"'(.*?)\\n'", cfg)).replace("$avdName", "test").replace("$apiLevel", "35") + "\n"
s = repo + "/sysroot"
env = {"PATH": f"{sdk}/platform-tools:{sdk}/emulator:/usr/bin:/bin", "LD_LIBRARY_PATH": f"{sdk}/emulator/lib64:{sdk}/emulator/lib64/gles_swiftshader:{s}/usr/lib/x86_64-linux-gnu:{s}/lib/x86_64-linux-gnu",
       "HOME": d, "TMPDIR": d, "USER": "android", "LOGNAME": "android", "ANDROID_SDK_ROOT": sdk, "ANDROID_HOME": sdk, "ANDROID_AVD_HOME": d + "/.android/avd", "ANDROID_EMULATOR_HOME": d + "/.android",
       "ANDROID_USER_HOME": d + "/.android", "ANDROID_ADB_SERVER_PORT": "42111", "ADB_VENDOR_KEYS": d + "/.android", "XDG_CONFIG_HOME": d + "/.config", "XDG_CACHE_HOME": d + "/.cache", "XDG_RUNTIME_DIR": d + "/xdg-runtime", "TZ": "UTC"}
shutil.rmtree(d, ignore_errors=True)
for x in ("/.android/avd/test.avd", "/.config", "/.cache", "/xdg-runtime"): os.makedirs(d + x)
open(d + "/.android/avd/test.avd/config.ini", "w").write(cfg)
open(d + "/.android/avd/test.ini", "w").write(f"avd.ini.encoding=UTF-8\npath={d}/.android/avd/test.avd\npath.rel=avd/test.avd\ntarget=android-35\n")
def adb(*a, timeout=120):
    try: return sp.run([sdk + "/platform-tools/adb", "-s", "emulator-5560"] + list(a), env=env, capture_output=True, text=True, timeout=timeout)
    except sp.TimeoutExpired: return sp.CompletedProcess(a, -1, "", "timeout")
sp.run([sdk + "/platform-tools/adb", "start-server"], env=env)
log = open(d + "/emu.log", "w")
p = sp.Popen([sdk + "/emulator/emulator", "-avd", "test", "-no-window", "-no-audio", "-no-boot-anim", "-gpu", "swiftshader_indirect", "-accel", "on", "-ports", "5560,5561", "-no-metrics",
              "-no-snapshot", "-wipe-data"], cwd=d, env=env, stdout=log, stderr=sp.STDOUT, start_new_session=True)
t = time.time(); ok = False
while time.time() - t < 240 and p.poll() is None:
    if adb("shell", "getprop", "sys.boot_completed", timeout=10).stdout.strip() == "1": ok = True; break
    time.sleep(1)
print(f"boot: {'ok' if ok else 'FAILED'} in {time.time() - t:.1f} s")
if not ok: print(open(d + "/emu.log").read()[-4000:]); sys.exit(1)
rounds = int(sys.argv[2]); sides = [a.split("=", 1) for a in sys.argv[3:]]; R = {n: {"install": [], "start": []} for n, _ in sides}
for i in range(rounds):
    for n, rest in (sides if i % 2 == 0 else sides[::-1]):
        apk, pkg = rest.rsplit(":", 1); adb("uninstall", pkg)
        t = time.perf_counter(); r = adb("install", "-r", apk); ti = time.perf_counter() - t
        c = [x.strip() for x in adb("shell", "cmd", "package", "resolve-activity", "--brief", "-c", "android.intent.category.LAUNCHER", pkg).stdout.split("\n") if "/" in x and " " not in x.strip()]
        s = adb("shell", "am", "start", "-W", "-n", (c or ["none/none"])[-1]).stdout; m = re.search(r"TotalTime: (\d+)", s)
        R[n]["install"].append(ti); R[n]["start"].append(int(m.group(1)) / 1000 if m else float("nan"))
        print(f"{n} round {i}: install {ti:.2f} s (rc {r.returncode} {r.stdout.strip()[-30:]}), am start TotalTime {m.group(1) if m else '?'} ms", flush=True)
        adb("shell", "am", "force-stop", pkg); time.sleep(1)
import statistics as st
a = sides[0][0]
print("\n| side | install median (min..max) | first start TotalTime median | install faster than " + a + " |\n|---|---|---|---|")
for n, _ in sides:
    v = R[n]["install"]; print(f"| {n} | {st.median(v):.2f} ({min(v):.2f}..{max(v):.2f}) | {st.median(R[n]['start']):.2f} | {sum(x < y for x, y in zip(v, R[a]['install']))}/{len(v)} |")
os.killpg(p.pid, signal.SIGKILL); p.wait()
