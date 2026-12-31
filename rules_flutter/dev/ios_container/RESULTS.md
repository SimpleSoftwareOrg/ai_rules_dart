# iOS simulator container results

Fill this in on the Mac. Keep everything under `out/`. Do not paste local
private paths or Apple binaries.

## Versions and machine

| Item | Value |
| --- | --- |
| macOS version | |
| Apple chip / Mac model (no serial) | |
| Total memory / free memory at start | |
| Free disk at start | |
| Xcode version (`xcodebuild -version`) | |
| Xcode developer dir (`xcode-select -p`) | |
| Simulator runtime (`xcrun simctl list runtimes`) | |
| Container engine and version | |
| Image platforms built (`linux/arm64`, `linux/amd64`) | |
| arm64 build ran natively / under emulation / not built | |
| Swift (`swiftc --version` in image) | |
| LLVM toolset / `ld64.lld --version` in image | |
| xtool (`xtool --version` in image) | |
| Bazel (`bazel version` in image) | |
| Bazelisk version | |
| Flutter version/engine revision used by s7 | |

## Peak container memory

Read from `out/container-peak-memory.txt` (bytes, appended by the container
guard after each command). Also note which command produced the highest value.

| Command | Peak memory (bytes) | Peak memory (GiB) |
| --- | --- | --- |
| highest command: | | |

## Steps

Result is `ok` or the first `FAIL sN: ...` line. Put the log path in Evidence.

| Step | Result | Evidence (under `out/`) | Notes / first error |
| --- | --- | --- | --- |
| s1 iPhoneSimulator SDK visible | | `s1/s1.log` | |
| s2 C compile + link arm64 simulator | | `s2/s2.log` | |
| s3 Swift + Foundation | | `s3/s3.log` | |
| s4 Swift + UIKit | | `s4/s4.log` | |
| s5 UIKit `.app` + ad hoc signature | | `s5/s5.log` | |
| s6 simctl install/launch + red screenshot | | `s6/s6.log`, `s6/screenshot.png` | |
| s7 Flutter framework + Bazel kernel/assets + runner `.app` | | `s7/s7.log` | |
| s8 simctl launch + first frame reported | | `s8/s8.log`, `s8/screenshot.png`, `s8/simulator.log` | |

## Overall

- Steps passed: `___ / 8`
- First failing step and exact first error:
- Blocking issue or next experiment:

## Comparisons (optional)

If comparing two runs or settings, report an instruction count or CPU count,
not wall-clock seconds. State the metric, tool, and how it was counted.

| Comparison | Metric (instructions or CPU counts) | Baseline | Changed |
| --- | --- | --- | --- |
| | | | |

## Checklist

- [ ] `doctor.sh` passed on the Mac
- [ ] Image built for `linux/arm64` (arm64 container build tested or noted)
- [ ] `out/s1` through `out/s8` present (or the failing step's log present)
- [ ] `out/container-peak-memory.txt` present
- [ ] screenshots present for s6 and s8 if those steps passed
- [ ] no private paths, Apple binaries, or secrets included
