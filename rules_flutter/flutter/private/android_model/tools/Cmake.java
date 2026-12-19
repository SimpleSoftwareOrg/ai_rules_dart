// Runs CMake and Ninja offline for one Android Gradle project and one ABI.
//
// `cmake --cmake <cmake> --ninja <ninja> --toolchain <android.toolchain.cmake>
//  --cmakelists <CMakeLists.txt> --abi <abi> --platform <android-N> --stl <stl>
//  [--build-type Debug|Release|RelWithDebInfo|MinSizeRel] --out <dir>
//  [--project <gradle path>] [--arg <cmake arg>]... [--cflag <flag>]...
//  [--cppflag <flag>]... [--target <target>]...`
//
// Builds inside a scratch directory, strips build-folder absolute paths from objects and debug
// info (`-ffile-prefix-map` and `-fdebug-compilation-dir=.`), refuses network downloads
// (`FetchContent`, `ExternalProject`, `file(DOWNLOAD)`), sets
// `ANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON`, and copies the built `.so` files into `--out`.
package rules_flutter.android;

import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

final class Cmake {
  private static final Pattern FILE_NETWORK_OP =
      Pattern.compile("(?is)\\bfile\\s*\\(\\s*(DOWNLOAD|UPLOAD)\\b");

  static int run(List<String> args, PrintStream err) throws Exception {
    return run(args, err, System.getenv());
  }

  static int run(List<String> args, PrintStream err, Map<String, String> env) throws Exception {
    ToolArgs a = new ToolArgs(args, List.of());
    String cmakeExe =
        Paths.get(HostPaths.forHost(a.one("--cmake"))).toAbsolutePath().normalize().toString();
    Path ninjaExe =
        Paths.get(HostPaths.forHost(a.one("--ninja"))).toAbsolutePath().normalize();
    Path toolchain = Paths.get(a.one("--toolchain")).toAbsolutePath().normalize();
    Path cmakeLists = Paths.get(a.one("--cmakelists")).toAbsolutePath().normalize();
    String abi = a.one("--abi");
    String platform = a.one("--platform");
    String stl = a.one("--stl");
    String buildType = normalizeBuildType(a.opt("--build-type"));
    Path outDir = Paths.get(a.one("--out")).toAbsolutePath().normalize();
    String project = a.opt("--project");

    if (!Files.isRegularFile(cmakeLists)) {
      err.println("rdf_cmake: CMakeLists.txt does not exist: " + cmakeLists);
      return 1;
    }
    Path srcDir = cmakeLists.getParent();
    String downloadRef = findNetworkFileOp(srcDir);
    if (downloadRef != null) {
      err.println(
          "rdf_cmake: network downloads (file(DOWNLOAD)) are not supported in offline Bazel builds ("
              + downloadRef
              + ")");
      return 1;
    }

    Path ndkRoot = toolchain.getParent().getParent().getParent();
    Path scratch = Files.createTempDirectory("rdf-cmake-");
    try {
      Path buildDir = Files.createDirectories(scratch.resolve("build"));
      Path libOutDir = Files.createDirectories(scratch.resolve("lib"));
      Path modsDir = Files.createDirectories(scratch.resolve("mods"));
      writeOfflineModules(modsDir);

      Path wrapperToolchain = scratch.resolve("rdf-toolchain.cmake");
      List<String> prefixFlags =
          prefixMapFlags(Paths.get("").toAbsolutePath().normalize(), ndkRoot, srcDir, buildDir);
      writeWrapperToolchain(
          wrapperToolchain, toolchain, modsDir, a.all("--cflag"), a.all("--cppflag"), prefixFlags);

      List<String> configureCmd =
          buildConfigureCmd(
              cmakeExe,
              srcDir,
              buildDir,
              ninjaExe,
              wrapperToolchain,
              ndkRoot,
              libOutDir,
              modsDir,
              abi,
              platform,
              stl,
              buildType,
              a.all("--arg"));

      Map<String, String> childEnv = childEnvironment(env);
      StringBuilder output = new StringBuilder();
      int rc = exec(configureCmd, srcDir, childEnv, output);
      if (rc != 0) {
        reportFailure(err, project, abi, "CMake configure", output.toString());
        return 1;
      }

      List<String> buildCmd = buildBuildCmd(cmakeExe, buildDir, a.all("--target"));
      StringBuilder buildOutput = new StringBuilder();
      rc = exec(buildCmd, buildDir, childEnv, buildOutput);
      if (rc != 0) {
        reportFailure(err, project, abi, "CMake build", buildOutput.toString());
        return 1;
      }

      collectLibraries(libOutDir, buildDir, outDir);
      if ("c++_shared".equals(stl)) {
        copySharedStl(ndkRoot, abi, outDir);
      }
      return 0;
    } finally {
      deleteTree(scratch);
    }
  }

  static String normalizeBuildType(String raw) {
    if (raw == null || raw.isBlank()) return "Debug";
    String lower = raw.toLowerCase(Locale.ROOT);
    if (lower.equals("debug")) return "Debug";
    if (lower.equals("release")) return "Release";
    if (lower.equals("relwithdebinfo")) return "RelWithDebInfo";
    if (lower.equals("minsizerel")) return "MinSizeRel";
    return raw;
  }

  /** Converts a path to CMake's forward-slash convention (safe on Windows, macOS, and Linux). */
  static String cmakePath(Path path) {
    return path.toString().replace('\\', '/');
  }

  static String findNetworkFileOp(Path srcDir) throws IOException {
    if (!Files.isDirectory(srcDir)) return null;
    List<Path> files = new ArrayList<>();
    try (Stream<Path> walk = Files.walk(srcDir)) {
      walk.filter(Files::isRegularFile)
          .filter(
              p -> {
                String name = p.getFileName().toString();
                if (!name.equals("CMakeLists.txt") && !name.endsWith(".cmake")) return false;
                for (Path part : srcDir.relativize(p)) {
                  String s = part.toString();
                  if (s.startsWith(".") || s.equals("build") || s.equals(".cxx")) return false;
                }
                return true;
              })
          .sorted()
          .forEach(files::add);
    }
    for (Path f : files) {
      String text = stripCmakeComments(Files.readString(f, StandardCharsets.UTF_8));
      Matcher m = FILE_NETWORK_OP.matcher(text);
      if (m.find()) return f.toString();
    }
    return null;
  }

  private static String stripCmakeComments(String text) {
    StringBuilder out = new StringBuilder(text.length());
    for (String line : text.split("\n", -1)) {
      int hash = line.indexOf('#');
      out.append(hash >= 0 ? line.substring(0, hash) : line).append('\n');
    }
    return out.toString();
  }

  static List<String> prefixMapFlags(Path cwd, Path ndkRoot, Path srcDir, Path buildDir) {
    Map<String, String> mappings = new LinkedHashMap<>();
    addPrefixMapping(mappings, cwd, ".");
    addPrefixMapping(mappings, toRealOrSame(cwd), ".");
    addPrefixMapping(mappings, ndkRoot, "ndk");
    addPrefixMapping(mappings, toRealOrSame(ndkRoot), "ndk");
    addPrefixMapping(mappings, srcDir, "src");
    addPrefixMapping(mappings, toRealOrSame(srcDir), "src");
    addPrefixMapping(mappings, buildDir, "build");
    addPrefixMapping(mappings, toRealOrSame(buildDir), "build");

    List<Map.Entry<String, String>> entries = new ArrayList<>(mappings.entrySet());
    entries.sort((a, b) -> Integer.compare(b.getKey().length(), a.getKey().length()));

    List<String> flags = new ArrayList<>();
    for (Map.Entry<String, String> e : entries) {
      flags.add("-ffile-prefix-map=" + e.getKey() + "=" + e.getValue());
    }
    flags.add("-fdebug-compilation-dir=.");
    return flags;
  }

  private static void addPrefixMapping(Map<String, String> out, Path path, String replacement) {
    if (path == null) return;
    String p = cmakePath(path.toAbsolutePath().normalize());
    if (!p.isEmpty()) out.putIfAbsent(p, replacement);
  }

  private static Path toRealOrSame(Path p) {
    try {
      return p.toRealPath().normalize();
    } catch (IOException e) {
      return p.toAbsolutePath().normalize();
    }
  }

  static void writeOfflineModules(Path modsDir) throws IOException {
    Files.writeString(
        modsDir.resolve("FetchContent.cmake"),
        String.join(
            "\n",
            "if(NOT _RDF_FETCHCONTENT_INCLUDED)",
            "  set(_RDF_FETCHCONTENT_INCLUDED TRUE)",
            "  include(\"${CMAKE_ROOT}/Modules/FetchContent.cmake\")",
            "  set(_RDF_FORBIDDEN_DOWNLOAD_ARGS URL GIT_REPOSITORY HG_REPOSITORY SVN_REPOSITORY CVS_REPOSITORY)",
            "  function(_rdf_check_offline caller name)",
            "    set(_prev \"\")",
            "    foreach(_arg IN LISTS ARGN)",
            "      if(_arg IN_LIST _RDF_FORBIDDEN_DOWNLOAD_ARGS)",
            "        message(FATAL_ERROR \"rdf_cmake: network downloads (${caller}(${name})) are not supported in offline Bazel builds\")",
            "      endif()",
            "      if(_prev STREQUAL \"DOWNLOAD_COMMAND\" AND NOT \"${_arg}\" STREQUAL \"\")",
            "        message(FATAL_ERROR \"rdf_cmake: network downloads (${caller}(${name})) are not supported in offline Bazel builds\")",
            "      endif()",
            "      set(_prev \"${_arg}\")",
            "    endforeach()",
            "  endfunction()",
            "  function(FetchContent_Declare name)",
            "    _rdf_check_offline(FetchContent_Declare \"${name}\" ${ARGN})",
            "    _FetchContent_Declare(\"${name}\" ${ARGN})",
            "  endfunction()",
            "  function(FetchContent_Populate name)",
            "    _rdf_check_offline(FetchContent_Populate \"${name}\" ${ARGN})",
            "    _FetchContent_Populate(\"${name}\" ${ARGN})",
            "  endfunction()",
            "  macro(FetchContent_MakeAvailable)",
            "    _FetchContent_MakeAvailable(${ARGN})",
            "  endmacro()",
            "endif()",
            ""));
    Files.writeString(
        modsDir.resolve("ExternalProject.cmake"),
        String.join(
            "\n",
            "if(NOT _RDF_EXTERNALPROJECT_INCLUDED)",
            "  set(_RDF_EXTERNALPROJECT_INCLUDED TRUE)",
            "  include(\"${CMAKE_ROOT}/Modules/ExternalProject.cmake\")",
            "  set(_RDF_EP_FORBIDDEN_ARGS URL GIT_REPOSITORY HG_REPOSITORY SVN_REPOSITORY CVS_REPOSITORY)",
            "  function(ExternalProject_Add name)",
            "    set(_prev \"\")",
            "    foreach(_arg IN LISTS ARGN)",
            "      if(_arg IN_LIST _RDF_EP_FORBIDDEN_ARGS)",
            "        message(FATAL_ERROR \"rdf_cmake: network downloads (ExternalProject_Add(${name})) are not supported in offline Bazel builds\")",
            "      endif()",
            "      if(_prev STREQUAL \"DOWNLOAD_COMMAND\" AND NOT \"${_arg}\" STREQUAL \"\")",
            "        message(FATAL_ERROR \"rdf_cmake: network downloads (ExternalProject_Add(${name})) are not supported in offline Bazel builds\")",
            "      endif()",
            "      set(_prev \"${_arg}\")",
            "    endforeach()",
            "    _ExternalProject_Add(\"${name}\" ${ARGN})",
            "  endfunction()",
            "endif()",
            ""));
  }

  static void writeWrapperToolchain(
      Path wrapper,
      Path ndkToolchain,
      Path modsDir,
      List<String> cFlags,
      List<String> cppFlags,
      List<String> prefixFlags)
      throws IOException {
    List<String> cAll = new ArrayList<>(cFlags);
    cAll.addAll(prefixFlags);
    List<String> cppAll = new ArrayList<>(cppFlags);
    cppAll.addAll(prefixFlags);
    List<String> asmAll = new ArrayList<>();
    for (String f : prefixFlags) {
      if (f.startsWith("-ffile-prefix-map=")) {
        asmAll.add("-fdebug-prefix-map=" + f.substring("-ffile-prefix-map=".length()));
      } else {
        asmAll.add(f);
      }
    }
    Files.writeString(
        wrapper,
        String.join(
            "\n",
            "set(FETCHCONTENT_FULLY_DISCONNECTED ON CACHE BOOL \"\" FORCE)",
            "list(PREPEND CMAKE_MODULE_PATH \"" + escapeCmakeString(cmakePath(modsDir)) + "\")",
            "include(\"" + escapeCmakeString(cmakePath(ndkToolchain)) + "\")",
            "if(NOT _RDF_FLAGS_APPLIED)",
            "  set(_RDF_FLAGS_APPLIED TRUE)",
            "  string(APPEND CMAKE_C_FLAGS \" " + escapeCmakeString(String.join(" ", cAll)) + "\")",
            "  string(APPEND CMAKE_CXX_FLAGS \" " + escapeCmakeString(String.join(" ", cppAll)) + "\")",
            "  string(APPEND CMAKE_ASM_FLAGS \" " + escapeCmakeString(String.join(" ", asmAll)) + "\")",
            "endif()",
            ""));
  }

  private static String escapeCmakeString(String s) {
    return s.replace("\\", "\\\\").replace("\"", "\\\"").replace("$", "\\$");
  }

  static List<String> buildConfigureCmd(
      String cmakeExe,
      Path srcDir,
      Path buildDir,
      Path ninjaExe,
      Path wrapperToolchain,
      Path ndkRoot,
      Path libOutDir,
      Path modsDir,
      String abi,
      String platform,
      String stl,
      String buildType,
      List<String> extraArgs) {
    List<String> cmd = new ArrayList<>();
    cmd.add(cmakeExe);
    cmd.add("-S");
    cmd.add(cmakePath(srcDir));
    cmd.add("-B");
    cmd.add(cmakePath(buildDir));
    cmd.add("-G");
    cmd.add("Ninja");
    cmd.add("-DCMAKE_MAKE_PROGRAM=" + cmakePath(ninjaExe));
    cmd.add("-DCMAKE_SYSTEM_NAME=Android");
    cmd.add("-DCMAKE_EXPORT_COMPILE_COMMANDS=ON");
    for (int i = 0; i < extraArgs.size(); i++) {
      String arg = extraArgs.get(i);
      if (arg.equals("-G")) {
        i++;
        continue;
      }
      if (arg.startsWith("-G")) continue;
      if (isManagedCmakeArg(arg)) continue;
      cmd.add(arg);
    }
    cmd.add("-DCMAKE_BUILD_TYPE=" + buildType);
    cmd.add("-DANDROID_ABI=" + abi);
    cmd.add("-DCMAKE_ANDROID_ARCH_ABI=" + abi);
    cmd.add("-DANDROID_PLATFORM=" + platform);
    cmd.add("-DANDROID_STL=" + stl);
    cmd.add("-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON");
    cmd.add("-DCMAKE_ANDROID_NDK=" + cmakePath(ndkRoot));
    cmd.add("-DANDROID_NDK=" + cmakePath(ndkRoot));
    cmd.add("-DCMAKE_TOOLCHAIN_FILE=" + cmakePath(wrapperToolchain));
    cmd.add("-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=" + cmakePath(libOutDir));
    cmd.add("-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=" + cmakePath(libOutDir));
    cmd.add("-DCMAKE_MODULE_PATH=" + cmakePath(modsDir));
    return cmd;
  }

  private static boolean isManagedCmakeArg(String arg) {
    return arg.startsWith("-DCMAKE_TOOLCHAIN_FILE=")
        || arg.startsWith("-DCMAKE_MAKE_PROGRAM=")
        || arg.startsWith("-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=")
        || arg.startsWith("-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=")
        || arg.startsWith("-DCMAKE_MODULE_PATH=")
        || arg.startsWith("-DANDROID_ABI=")
        || arg.startsWith("-DCMAKE_ANDROID_ARCH_ABI=")
        || arg.startsWith("-DANDROID_PLATFORM=")
        || arg.startsWith("-DANDROID_STL=")
        || arg.startsWith("-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=")
        || arg.startsWith("-DCMAKE_BUILD_TYPE=");
  }

  static List<String> buildBuildCmd(String cmakeExe, Path buildDir, List<String> targets) {
    List<String> cmd = new ArrayList<>();
    cmd.add(cmakeExe);
    cmd.add("--build");
    cmd.add(cmakePath(buildDir));
    if (!targets.isEmpty()) {
      cmd.add("--target");
      cmd.addAll(targets);
    }
    return cmd;
  }

  private static Map<String, String> childEnvironment(Map<String, String> env) {
    Map<String, String> out = new LinkedHashMap<>();
    for (String key : List.of("PATH", "Path", "TEMP", "TMP", "TMPDIR", "SystemRoot", "WINDIR")) {
      String v = env.get(key);
      if (v != null) out.put(key, v);
    }
    out.put("ZERO_AR_DATE", "1");
    out.put("SOURCE_DATE_EPOCH", "0");
    return out;
  }

  private static int exec(List<String> cmd, Path cwd, Map<String, String> env, StringBuilder out)
      throws IOException, InterruptedException {
    ProcessBuilder pb = new ProcessBuilder(cmd).directory(cwd.toFile()).redirectErrorStream(true);
    pb.environment().clear();
    pb.environment().putAll(env);
    Process p = pb.start();
    out.append(new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8));
    return p.waitFor();
  }

  private static void reportFailure(
      PrintStream err, String project, String abi, String phase, String output) {
    err.print(output);
    String who = project != null && !project.isEmpty() ? " for project " + project : "";
    err.println("rdf_cmake: " + phase + " failed" + who + " (" + abi + ")");
    if (output.contains("Couldn't resolve host")
        || output.contains("Couldn't connect to server")
        || output.contains("Network is unreachable")
        || output.contains("FETCHCONTENT_")) {
      err.println("rdf_cmake: network downloads are not supported in offline Bazel builds");
    }
  }

  static void collectLibraries(Path libOutDir, Path buildDir, Path outDir) throws IOException {
    Files.createDirectories(outDir);
    Set<String> copied = new LinkedHashSet<>();
    copySosFrom(libOutDir, outDir, copied, false);
    copySosFrom(buildDir, outDir, copied, true);
  }

  static void copySharedStl(Path ndkRoot, String abi, Path outDir) throws IOException {
    Path dest = outDir.resolve("libc++_shared.so");
    if (Files.exists(dest)) return;
    Path src = ndkRoot == null ? null : findSharedStl(ndkRoot, abi);
    if (src == null) {
      throw new IOException(
          "libc++_shared.so not found for ABI " + abi + " (stl=c++_shared) under NDK root " + ndkRoot);
    }
    Files.createDirectories(outDir);
    Files.copy(src, dest, StandardCopyOption.REPLACE_EXISTING);
  }

  static Path findSharedStl(Path ndkRoot, String abi) throws IOException {
    String triple = abiTriple(abi);
    if (triple != null) {
      Path prebuilt = ndkRoot.resolve("toolchains/llvm/prebuilt");
      if (Files.isDirectory(prebuilt)) {
        List<Path> matches;
        try (Stream<Path> hosts = Files.list(prebuilt)) {
          matches = hosts
              .filter(Files::isDirectory)
              .sorted()
              .map(h -> h.resolve("sysroot/usr/lib").resolve(triple).resolve("libc++_shared.so"))
              .filter(Files::isRegularFile)
              .toList();
        }
        if (!matches.isEmpty()) return matches.get(0);
      }
    }
    Path legacy = ndkRoot.resolve("sources/cxx-stl/llvm-libc++/libs").resolve(abi).resolve("libc++_shared.so");
    return Files.isRegularFile(legacy) ? legacy : null;
  }

  private static String abiTriple(String abi) {
    if ("arm64-v8a".equals(abi)) return "aarch64-linux-android";
    if ("armeabi-v7a".equals(abi)) return "arm-linux-androideabi";
    if ("x86".equals(abi)) return "i686-linux-android";
    if ("x86_64".equals(abi)) return "x86_64-linux-android";
    return null;
  }

  private static void copySosFrom(
      Path root, Path outDir, Set<String> copied, boolean skipCmakeFiles) throws IOException {
    if (!Files.isDirectory(root)) return;
    List<Path> sos = new ArrayList<>();
    try (Stream<Path> walk = Files.walk(root)) {
      walk.filter(Files::isRegularFile)
          .filter(p -> p.getFileName().toString().endsWith(".so"))
          .filter(
              p -> {
                if (!skipCmakeFiles) return true;
                for (Path part : root.relativize(p)) {
                  if (part.toString().equals("CMakeFiles")) return false;
                }
                return true;
              })
          .sorted()
          .forEach(sos::add);
    }
    for (Path so : sos) {
      String name = so.getFileName().toString();
      if (copied.add(name)) {
        Files.copy(so, outDir.resolve(name), StandardCopyOption.REPLACE_EXISTING);
      }
    }
  }

  private static void deleteTree(Path root) throws IOException {
    if (!Files.exists(root)) return;
    try (Stream<Path> walk = Files.walk(root)) {
      walk.sorted(Comparator.reverseOrder()).forEach(p -> {
        try {
          Files.deleteIfExists(p);
        } catch (IOException ignored) {
        }
      });
    }
  }
}
