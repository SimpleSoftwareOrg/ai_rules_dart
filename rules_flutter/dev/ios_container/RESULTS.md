# iOS simulator container results

Fill this in on the Mac. Keep everything under `out/`. Do not paste local
private paths or Apple binaries.

## Versions and machine

| Item | Value |
| --- | --- |
| macOS version | 27.3.1 (26C91) |
| Apple chip / Mac model (no serial) | Apple M6, Mac18,5 |
| Total memory / free memory at start | 16 GiB / 5.6 GiB |
| Free disk at start | 86.5 GiB |
| Xcode version (`xcodebuild -version`) | 27.3 (27C47), simulator SDK 27.3 |
| Xcode developer dir (`xcode-select -p`) | `/Applications/Xcode.app/Contents/Developer` |
| Simulator runtime (`xcrun simctl list runtimes`) | iOS 27.2 (24B8117) |
| Container engine and version | Colima 0.10.3 (vz, virtiofs; 4 CPUs, 6 GiB), Docker 29.5.2 |
| Image platforms built (`linux/arm64`, `linux/amd64`) | `linux/arm64` |
| arm64 build ran natively / under emulation / not built | natively |
| Swift (`swiftc --version` in image) | 6.4.4 |
| LLVM toolset / `ld64.lld --version` in image | v1.4.0 / LLD 23.1.7 |
| xtool (`xtool --version` in image) | 2.0.0-beta.6 |
| Bazel (`bazel version` in image) | 9.3.0 |
| Bazelisk version | 1.31.0 |
| Flutter version used by s9 and s11 | 3.47.7 |

## Peak container memory

Read from `out/container-peak-memory.txt` (bytes, appended by the container
guard after each command). Also note which command produced the highest value.

| Command | Peak memory (bytes) | Peak memory (GiB) |
| --- | --- | --- |
| highest command: a Bazel build (s7, s9 or s11) | 4215398400 | 3.93 |

## Steps

Result is `ok` or the first `FAIL sN: ...` line. Put the log path in Evidence.

| Step | Result | Evidence (under `out/`) | Notes / first error |
| --- | --- | --- | --- |
| s1 iPhoneSimulator SDK visible | ok | `s1/s1.log` | |
| s2 C compile + link arm64 simulator | ok | `s2/s2.log` | |
| s3 Swift + Foundation | ok | `s3/s3.log` | Foundation read from `.swiftinterface` |
| s4 Swift + UIKit | ok | `s4/s4.log` | UIKit read from `.swiftinterface` |
| s5 UIKit `.app` + ad hoc signature | ok | `s5/s5.log` | needed `-parse-as-library` |
| s6 simctl install/launch + red screenshot | ok | `s6/s6.log`, `s6/screenshot.png` | centre rgb(255,0,0) |
| s7 Flutter framework + Bazel kernel/assets + runner `.app` | ok | `s7/s7.log` | needed `-parse-as-library`, writable copies, and a bundle check that allows an empty `vm_snapshot_data` |
| s8 simctl launch + first frame reported | ok | `s8/s8.log`, `s8/screenshot.png`, `s8/simulator.log` | |
| s9 Bazel builds `//container:plain` | ok | `s9/s9.log` | needed `zip` in the image, SDK version 27.3 and the `.ipa` path from the execution root; 3 signed binaries |
| s10 first frame of that app | ok | `s10/s10.log`, `s10/screenshot.png` | |
| s11 Bazel builds `//container:pods` (eight plugins) | ok | `s11/s11.log` | 21 signed binaries |
| s12 first frame of that app | ok | `s12/s12.log`, `s12/screenshot.png` | |

## Overall

- Steps passed: `12 / 12`
- First failing step and exact first error: none after the fixes named above
- Blocking issue or next experiment:

## Comparisons (optional)

If comparing two runs or settings, report an instruction count or CPU count,
not wall-clock seconds. State the metric, tool, and how it was counted.

| Comparison | Metric (instructions or CPU counts) | Baseline | Changed |
| --- | --- | --- | --- |
| | | | |

## Checklist

- [x] `doctor.sh` passed on the Mac
- [x] Image built for `linux/arm64` (arm64 container build tested or noted)
- [x] `out/s1` through `out/s8` present (or the failing step's log present)
- [x] `out/container-peak-memory.txt` present
- [x] screenshots present for s6 and s8 if those steps passed
- [x] no private paths, Apple binaries, or secrets included
