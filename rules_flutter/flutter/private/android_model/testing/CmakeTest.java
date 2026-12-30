// Unit tests for Cmake.java: command construction, prefix maps, offline download refusal, and
// .so collection with fake cmake/ninja scripts.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class CmakeTest {
  private static int failures = 0;

  private static void check(boolean ok, String what) {
    if (!ok) {
      System.err.println("FAIL: " + what);
      failures++;
    }
  }

  private static void pathAndBuildType() {
    check(
        Cmake.cmakePath(Paths.get("a\\b\\c.cmake")).equals("a/b/c.cmake"),
        "cmakePath normalizes backslashes to forward slashes");
    check("Debug".equals(Cmake.normalizeBuildType("debug")), "debug -> Debug");
    check("RelWithDebInfo".equals(Cmake.normalizeBuildType("relwithdebinfo")), "relwithdebinfo");
    check("Release".equals(Cmake.normalizeBuildType("release")), "release -> Release");
    check("MinSizeRel".equals(Cmake.normalizeBuildType("minsizerel")), "minsizerel");
    check("Debug".equals(Cmake.normalizeBuildType(null)), "null -> Debug");
  }

  private static void prefixMaps() {
    Path cwd = Paths.get("/tmp/ob1/execroot/_main");
    Path ndk = Paths.get("/work/sdk/ndk/28");
    Path src = Paths.get("/tmp/ob1/execroot/_main/external/hub/pkg/src");
    Path bld = Paths.get("/tmp/rdf-cmake-123/build");
    String cwdPath = Cmake.cmakePath(cwd.toAbsolutePath().normalize());
    String ndkPath = Cmake.cmakePath(ndk.toAbsolutePath().normalize());
    String srcPath = Cmake.cmakePath(src.toAbsolutePath().normalize());
    String bldPath = Cmake.cmakePath(bld.toAbsolutePath().normalize());
    List<String> flags = Cmake.prefixMapFlags(cwd, ndk, src, bld);
    check(
        flags.contains("-ffile-prefix-map=" + cwdPath + "=."),
        "cwd mapped to .: " + flags);
    check(
        flags.contains("-ffile-prefix-map=" + srcPath + "=src"),
        "longer src prefix mapped before cwd: " + flags);
    check(
        flags.indexOf("-ffile-prefix-map=" + srcPath + "=src")
            < flags.indexOf("-ffile-prefix-map=" + cwdPath + "=."),
        "longest prefix appears first: " + flags);
    check(flags.contains("-ffile-prefix-map=" + ndkPath + "=ndk"), "ndk mapped: " + flags);
    check(flags.contains("-ffile-prefix-map=" + bldPath + "=build"), "build mapped: " + flags);
    check(flags.contains("-fdebug-compilation-dir=."), "debug-compilation-dir set: " + flags);
  }

  private static void configureAndBuildCmds() {
    List<String> cmd =
        Cmake.buildConfigureCmd(
            "/sdk/cmake/3.22.1/bin/cmake",
            Paths.get("/src"),
            Paths.get("/bld"),
            Paths.get("/sdk/cmake/3.22.1/bin/ninja"),
            Paths.get("/bld/rdf-toolchain.cmake"),
            Paths.get("/sdk/ndk/28"),
            Paths.get("/lib"),
            Paths.get("/mods"),
            "arm64-v8a",
            "android-24",
            "c++_shared",
            "RelWithDebInfo",
            List.of("-Wno-dev", "-DFOO=bar", "-DANDROID_STL=c++_static", "-G", "Unix Makefiles"));
    check(cmd.contains("-G") && cmd.contains("Ninja"), "Ninja generator enforced: " + cmd);
    check(!cmd.contains("Unix Makefiles"), "user generator overridden: " + cmd);
    check(cmd.contains("-Wno-dev") && cmd.contains("-DFOO=bar"), "user args kept: " + cmd);
    check(cmd.contains("-DANDROID_STL=c++_shared"), "managed ANDROID_STL kept: " + cmd);
    check(!cmd.contains("-DANDROID_STL=c++_static"), "duplicate ANDROID_STL filtered: " + cmd);
    check(
        cmd.contains("-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"),
        "flexible page sizes enabled: " + cmd);
    check(cmd.contains("-DANDROID_ABI=arm64-v8a"), "ABI passed: " + cmd);
    check(cmd.contains("-DANDROID_PLATFORM=android-24"), "platform passed: " + cmd);

    List<String> b1 = Cmake.buildBuildCmd("cmake", Paths.get("/bld"), List.of());
    check(b1.equals(List.of("cmake", "--build", "/bld")), "default build cmd: " + b1);
    List<String> b2 = Cmake.buildBuildCmd("cmake", Paths.get("/bld"), List.of("foo", "bar"));
    check(
        b2.equals(List.of("cmake", "--build", "/bld", "--target", "foo", "bar")),
        "targeted build cmd: " + b2);
  }

  private static void downloadScan(Path tmp) throws Exception {
    Path ok = Files.createDirectories(tmp.resolve("scan_ok"));
    Files.writeString(
        ok.resolve("CMakeLists.txt"),
        "# file(DOWNLOAD https://ignored.example/x.tar.gz out)\n"
            + "cmake_minimum_required(VERSION 3.10)\n"
            + "file(READ foo.txt BAR)\n");
    check(Cmake.findNetworkFileOp(ok) == null, "commented file(DOWNLOAD) and file(READ) allowed");

    Path bad = Files.createDirectories(tmp.resolve("scan_bad"));
    Files.writeString(bad.resolve("CMakeLists.txt"), "project(x)\ninclude(helper.cmake)\n");
    Files.writeString(
        bad.resolve("helper.cmake"),
        "file(DOWNLOAD https://example.com/a.tar.gz ${CMAKE_BINARY_DIR}/a.tar.gz)\n");
    String hit = Cmake.findNetworkFileOp(bad);
    check(hit != null && hit.endsWith("helper.cmake"), "detects file(DOWNLOAD) in included .cmake: " + hit);
  }

  private static void fakeExecution(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;

    Path root = Files.createDirectories(tmp.resolve("exec"));
    Path ndkTc = Files.createDirectories(root.resolve("ndk/28/build/cmake")).resolve("android.toolchain.cmake");
    Files.writeString(ndkTc, "# fake ndk toolchain\n");
    Path src = Files.createDirectories(root.resolve("plugin/src"));
    Path cm = src.resolve("CMakeLists.txt");
    Files.writeString(cm, "cmake_minimum_required(VERSION 3.10)\nproject(demo)\n");

    Path log = root.resolve("calls.log");
    Path fakeCmake = root.resolve("cmake");
    Files.writeString(
        fakeCmake,
        String.join(
            "\n",
            "#!/bin/sh",
            "set -e",
            "echo \"$@\" >> '" + log + "'",
            "if [ \"$1\" = \"--build\" ]; then",
            "  b=\"$2\"",
            "  lib=\"$(cat \"$b/lib_out_dir\")\"",
            "  mkdir -p \"$lib\" \"$b/CMakeFiles/CMakeTmp\" \"$b/sub\"",
            "  printf 'so1' > \"$lib/libdemo.so\"",
            "  printf 'so2' > \"$b/sub/libextra.so\"",
            "  printf 'tmp' > \"$b/CMakeFiles/CMakeTmp/libignored.so\"",
            "  exit 0",
            "fi",
            "for a in \"$@\"; do",
            "  case \"$a\" in",
            "    -B) next_b=1 ;;",
            "    -DCMAKE_LIBRARY_OUTPUT_DIRECTORY=*) lib=\"${a#-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=}\" ;;",
            "    -DCMAKE_TOOLCHAIN_FILE=*) tc=\"${a#-DCMAKE_TOOLCHAIN_FILE=}\" ;;",
            "    *) if [ \"$next_b\" = 1 ]; then b=\"$a\"; next_b=0; fi ;;",
            "  esac",
            "done",
            "cp \"$tc\" '" + root.resolve("recorded_toolchain.cmake") + "'",
            "printf '%s' \"$lib\" > \"$b/lib_out_dir\"",
            ""));
    Files.setPosixFilePermissions(fakeCmake, PosixFilePermissions.fromString("rwxr-xr-x"));

    Path fakeNinja = root.resolve("ninja");
    Files.writeString(fakeNinja, "#!/bin/sh\nexit 0\n");
    Files.setPosixFilePermissions(fakeNinja, PosixFilePermissions.fromString("rwxr-xr-x"));

    Path outDir = root.resolve("out");
    Map<String, String> env = new LinkedHashMap<>();
    env.put("PATH", System.getenv("PATH"));
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    List<String> args =
        new ArrayList<>(
            List.of(
                "--cmake",
                fakeCmake.toString(),
                "--ninja",
                fakeNinja.toString(),
                "--toolchain",
                ndkTc.toString(),
                "--cmakelists",
                cm.toString(),
                "--abi",
                "arm64-v8a",
                "--platform",
                "android-24",
                "--stl",
                "c++_static",
                "--build-type",
                "RelWithDebInfo",
                "--project",
                ":demo",
                "--out",
                outDir.toString(),
                "--cflag",
                "-DFOO=1",
                "--cppflag",
                "-DBAR=2",
                "--target",
                "demo"));
    int rc = Cmake.run(args, new PrintStream(errBuf, true, StandardCharsets.UTF_8), env);
    check(rc == 0, "fake cmake run succeeds: " + errBuf);
    check(
        "so1".equals(Files.readString(outDir.resolve("libdemo.so"))),
        "libdemo.so collected in out dir");
    check(
        "so2".equals(Files.readString(outDir.resolve("libextra.so"))),
        "libextra.so from subdir collected in out dir");
    check(!Files.exists(outDir.resolve("libignored.so")), "CMakeFiles CMakeTmp ignored");
    String tcText = Files.readString(root.resolve("recorded_toolchain.cmake"));
    check(tcText.contains("FETCHCONTENT_FULLY_DISCONNECTED ON"), "FetchContent disconnected in toolchain");
    check(tcText.contains("-DFOO=1") && tcText.contains("-DBAR=2"), "c/cpp flags in toolchain");
    check(tcText.contains("-ffile-prefix-map="), "prefix map flags in toolchain");
    String calls = Files.readString(log);
    check(calls.contains("-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"), "flexible page sizes passed");
    check(calls.contains("--target demo"), "target passed to cmake --build");

    // A CMakeLists.txt with file(DOWNLOAD) fails before invoking cmake.
    Path dlSrc = Files.createDirectories(root.resolve("dl_src"));
    Path dlCm = dlSrc.resolve("CMakeLists.txt");
    Files.writeString(dlCm, "cmake_minimum_required(VERSION 3.10)\nfile(DOWNLOAD https://x.invalid/a b)\n");
    ByteArrayOutputStream dlErr = new ByteArrayOutputStream();
    List<String> dlArgs = new ArrayList<>(args);
    dlArgs.set(dlArgs.indexOf(cm.toString()), dlCm.toString());
    int dlRc = Cmake.run(dlArgs, new PrintStream(dlErr, true, StandardCharsets.UTF_8), env);
    check(dlRc == 1, "file(DOWNLOAD) fails");
    check(
        dlErr.toString(StandardCharsets.UTF_8).contains("network downloads")
            && dlErr.toString(StandardCharsets.UTF_8).contains("not supported"),
        "download failure message explains offline refusal: " + dlErr);

    // stl=c++_shared fails loudly when libc++_shared.so is missing from the NDK sysroot.
    Path missingOut = root.resolve("out_missing_stl");
    List<String> sharedArgs = new ArrayList<>(args);
    sharedArgs.set(sharedArgs.indexOf("c++_static"), "c++_shared");
    sharedArgs.set(sharedArgs.indexOf(outDir.toString()), missingOut.toString());
    try {
      Cmake.run(sharedArgs, new PrintStream(errBuf, true, StandardCharsets.UTF_8), env);
      check(false, "c++_shared must fail loudly when libc++_shared.so is missing");
    } catch (java.io.IOException expected) {
      String msg = expected.getMessage();
      check(
          msg != null
              && msg.contains("arm64-v8a")
              && msg.contains("c++_shared")
              && msg.contains(root.resolve("ndk/28").toString()),
          "missing libc++_shared.so error names ABI, stl, and NDK root: " + msg);
    }

    // stl=c++_shared collects libc++_shared.so from the NDK sysroot into outDir once.
    Path sysrootLib =
        Files.createDirectories(
            root.resolve("ndk/28/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android"));
    Files.writeString(sysrootLib.resolve("libc++_shared.so"), "shared_stl_bytes");
    Path sharedOut = root.resolve("out_shared");
    sharedArgs.set(sharedArgs.indexOf(missingOut.toString()), sharedOut.toString());
    int sharedRc = Cmake.run(sharedArgs, new PrintStream(errBuf, true, StandardCharsets.UTF_8), env);
    check(sharedRc == 0, "c++_shared fake cmake run succeeds: " + errBuf);
    check(
        "shared_stl_bytes".equals(Files.readString(sharedOut.resolve("libc++_shared.so"))),
        "libc++_shared.so copied from NDK sysroot when stl=c++_shared");
  }

  public static void main(String[] args) throws Exception {
    Path tmp = Files.createTempDirectory("cmake-test");
    pathAndBuildType();
    prefixMaps();
    configureAndBuildCmds();
    downloadScan(tmp);
    fakeExecution(tmp);
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
