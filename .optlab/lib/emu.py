"""emu.py RUNTIME_REPO ADB: boots the headless runtime's emulator (the AVD the integration-test launcher writes) as emulator-5554,
seen by the adb server of ADB (the one the stock flutter tool uses), and leaves it running."""
import os, re, shutil, signal, subprocess as sp, sys, time
repo = os.path.realpath(sys.argv[1]); sdk = repo + "/sdk"; d = os.environ["RUNNER_TEMP"] + "/emu1"
src = os.environ["BASE"] + "/rules_flutter/flutter/private/tools/flutter_integration_test_android.dart"
text = open(src).read(); cfg = text[text.index("String buildAndroidAvdConfigContent"):]; cfg = cfg[cfg.index("}) =>") + 5:cfg.index(";\n")]
cfg = "\n".join(re.findall(r"'(.*?)\\n'", cfg)).replace("$avdName", "test").replace("$apiLevel", "35") + "\n"
s = repo + "/sysroot"
env = {"PATH": f"{sdk}/platform-tools:{sdk}/emulator:/usr/bin:/bin", "LD_LIBRARY_PATH": f"{sdk}/emulator/lib64:{sdk}/emulator/lib64/gles_swiftshader:{s}/usr/lib/x86_64-linux-gnu:{s}/lib/x86_64-linux-gnu",
       "HOME": d, "TMPDIR": d, "USER": "android", "LOGNAME": "android", "ANDROID_SDK_ROOT": sdk, "ANDROID_HOME": sdk, "ANDROID_AVD_HOME": d + "/.android/avd", "ANDROID_EMULATOR_HOME": d + "/.android",
       "ANDROID_USER_HOME": d + "/.android", "ADB_VENDOR_KEYS": d + "/.android", "XDG_CONFIG_HOME": d + "/.config", "XDG_CACHE_HOME": d + "/.cache", "XDG_RUNTIME_DIR": d + "/xdg-runtime", "TZ": "UTC"}
shutil.rmtree(d, ignore_errors=True)
for x in ("/.android/avd/test.avd", "/.config", "/.cache", "/xdg-runtime"): os.makedirs(d + x)
open(d + "/.android/avd/test.avd/config.ini", "w").write(cfg)
open(d + "/.android/avd/test.ini", "w").write(f"avd.ini.encoding=UTF-8\npath={d}/.android/avd/test.avd\npath.rel=avd/test.avd\ntarget=android-35\n")
ADB = sys.argv[2]
def adb(*a, timeout=120):
    try: return sp.run([ADB, "-s", "emulator-5554"] + list(a), capture_output=True, text=True, timeout=timeout)
    except sp.TimeoutExpired: return sp.CompletedProcess(a, -1, "", "timeout")
sp.run([ADB, "start-server"])
log = open(d + "/emu.log", "w")
p = sp.Popen([sdk + "/emulator/emulator", "-avd", "test", "-no-window", "-no-audio", "-no-boot-anim", "-gpu", "swiftshader_indirect", "-accel", "on", "-ports", "5554,5555", "-no-metrics",
              "-no-snapshot", "-wipe-data"], cwd=d, env=env, stdout=log, stderr=sp.STDOUT, start_new_session=True)
t = time.time(); ok = False
while time.time() - t < 240 and p.poll() is None:
    if adb("shell", "getprop", "sys.boot_completed", timeout=10).stdout.strip() == "1": ok = True; break
    time.sleep(1)
print(f"boot: {'ok' if ok else 'FAILED'} in {time.time() - t:.1f} s")
if not ok: print(open(d + "/emu.log").read()[-4000:]); sys.exit(1)
print(adb("shell", "getprop", "ro.build.version.release").stdout.strip(), adb("shell", "getprop", "ro.product.cpu.abi").stdout.strip())
