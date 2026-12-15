"""emu.py RUNTIME_REPO NAME=APK:PACKAGE ...: one cold-booted emulator (the AVD the integration-test launcher writes); for each APK:
install, start, wait up to 75 s for a line with `rdf-plugins-done` from the app, print the app's `flutter` log lines. Exit 1 if any APK did not
print `rdf-plugins-done`."""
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
print(f"boot: {'ok' if ok else 'FAILED'} in {time.time() - t:.1f} s"); bad = not ok
for arg in sys.argv[2:] if ok else []:
    name, rest = arg.split("=", 1); apk, pkg = rest.rsplit(":", 1)
    i = adb("install", "-r", apk); adb("logcat", "-b", "all", "-c")
    c = [x.strip() for x in adb("shell", "cmd", "package", "resolve-activity", "--brief", "-c", "android.intent.category.LAUNCHER", pkg).stdout.split("\n") if "/" in x and " " not in x.strip()]
    st = adb("shell", "am", "start", "-n", (c or ["none/none"])[-1]); lines = []; t = time.time()
    while time.time() - t < 75:
        lines = [l for l in adb("logcat", "-d", "-v", "raw", "flutter:V", "AndroidRuntime:E", "DartVM:V", "*:S").stdout.splitlines() if l.strip() and not l.startswith("-----")]
        if any("rdf-plugins-done" in l or "FATAL" in l for l in lines): break
        time.sleep(1)
    done = any("rdf-plugins-done" in l for l in lines); bad |= not done
    print(f"{name}: {'rdf-plugins-done seen' if done else 'NO rdf-plugins-done'} after {time.time() - t:.1f} s; install {i.returncode} {i.stdout.strip()[-60:]} {i.stderr.strip()[-200:]}; start {st.stdout.strip()[-120:]}")
    for l in lines[:40]: print("   ", l[:300])
    adb("uninstall", pkg)
os.killpg(p.pid, signal.SIGKILL); p.wait()
if not ok: print(open(d + "/emu.log").read()[-4000:])
sys.exit(1 if bad else 0)
