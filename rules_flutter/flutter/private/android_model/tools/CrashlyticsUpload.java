// `bazel run //:app_release_crashlytics_upload`: uploads R8's mapping file and Dart `.symbols`
// files to Firebase Crashlytics, outside the build.
//
// Builds never access the network or require Firebase credentials. When the pin enables
// Crashlytics for a release variant, `flutter_android_app` emits `<name>_crashlytics_upload`
// pointing to a manifest of the app's `google_app_id`, `<name>_mapping`, `<name>_crashlytics_id`,
// and the `.symbols` files of `<name>_symbols`. This program reads that manifest, locates the
// `firebase` CLI (`FIREBASE_CLI` or `PATH`), prints each command before running it (or only prints
// with `--dry-run`), and skips any upload whose inputs are absent (such as R8 off or no symbols).
package rules_flutter.android;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.stream.Stream;

public final class CrashlyticsUpload {
  static final String CONFIG_PROPERTY = "rules_flutter.crashlytics_upload";

  static final String INSTALL_INSTRUCTIONS =
      "Install the Firebase CLI (https://firebase.google.com/docs/cli):\n"
          + "  npm install -g firebase-tools\n"
          + "or set FIREBASE_CLI=/path/to/firebase (firebase.cmd on Windows).";

  /** A user-facing failure; `main` prints the message and exits 1. */
  static final class Fail extends RuntimeException {
    Fail(String message) {
      super(message);
    }
  }

  /** Manifest written by `rdf_crashlytics_upload_config` in Starlark. */
  static final class Config {
    final String appId;
    final String mapping;
    final String resourceFile;
    final List<String> symbols;

    Config(String appId, String mapping, String resourceFile, List<String> symbols) {
      this.appId = appId == null ? "" : appId;
      this.mapping = mapping;
      this.resourceFile = resourceFile;
      this.symbols = symbols == null ? List.of() : List.copyOf(symbols);
    }
  }

  public static void main(String[] args) throws Exception {
    try {
      int rc =
          runMain(
              args,
              System.getProperty(CONFIG_PROPERTY),
              System.getenv(),
              System.out,
              System.err,
              isWindows());
      if (rc != 0) System.exit(rc);
    } catch (Fail f) {
      System.err.println("crashlytics_upload: " + f.getMessage());
      System.exit(1);
    }
  }

  static final class ParsedArgs {
    final String configLocation;
    final String[] remaining;

    ParsedArgs(String configLocation, String[] remaining) {
      this.configLocation = configLocation;
      this.remaining = remaining;
    }
  }

  static ParsedArgs extractConfigArg(String[] args, String configProperty) {
    String configLocation = null;
    List<String> remaining = new ArrayList<>();
    for (int i = 0; i < args.length; i++) {
      String arg = args[i];
      if (arg.equals("--config")) {
        if (i + 1 >= args.length || args[i + 1].isEmpty()) {
          throw new Fail("--config requires a manifest path");
        }
        configLocation = args[++i];
      } else if (arg.startsWith("--config=")) {
        String value = arg.substring("--config=".length());
        if (value.isEmpty()) {
          throw new Fail("--config requires a manifest path");
        }
        configLocation = value;
      } else {
        remaining.add(arg);
      }
    }
    if (configLocation == null) {
      configLocation = configProperty;
    }
    if (configLocation == null || configLocation.isEmpty()) {
      throw new Fail(
          "missing `--config` flag or `"
              + CONFIG_PROPERTY
              + "` system property; run via `bazel run //:<app>_crashlytics_upload`");
    }
    return new ParsedArgs(configLocation, remaining.toArray(new String[0]));
  }

  static int runMain(
      String[] args,
      String configProperty,
      Map<String, String> env,
      PrintStream out,
      PrintStream err,
      boolean windows)
      throws Exception {
    ParsedArgs parsed = extractConfigArg(args, configProperty);
    Path configPath = resolveRunfile(parsed.configLocation, env);
    if (!Files.isRegularFile(configPath)) {
      throw new Fail(
          "cannot find upload manifest "
              + parsed.configLocation
              + " (resolved to "
              + configPath
              + ")");
    }
    Config config = parseConfig(Files.readString(configPath, StandardCharsets.UTF_8));
    return execute(config, parsed.remaining, env, out, err, windows);
  }

  static boolean isWindows() {
    return System.getProperty("os.name", "").toLowerCase(Locale.ROOT).contains("windows");
  }

  static int execute(
      Config config,
      String[] args,
      Map<String, String> env,
      PrintStream out,
      PrintStream err,
      boolean windows)
      throws Exception {
    boolean dryRun = false;
    String appOverride = null;
    for (int i = 0; i < args.length; i++) {
      String arg = args[i];
      if (arg.equals("--dry-run")) {
        dryRun = true;
      } else if (arg.equals("--app")) {
        if (i + 1 >= args.length) {
          throw new Fail("--app requires a Firebase app id");
        }
        appOverride = args[++i];
      } else if (arg.startsWith("--app=")) {
        appOverride = arg.substring("--app=".length());
      } else if (arg.equals("-h") || arg.equals("--help")) {
        printUsage(out);
        return 0;
      } else {
        throw new Fail("unknown argument `" + arg + "` (known: --dry-run, --app <id>, --help)");
      }
    }

    if (appOverride != null && appOverride.isBlank()) {
      throw new Fail("--app requires a non-empty Firebase app id");
    }
    String appId = appOverride != null ? appOverride : config.appId;
    if (appId == null || appId.isBlank()) {
      throw new Fail("no Firebase app id (`google_app_id` is not in the pin); pass `-- --app <id>`");
    }

    Path mappingPath = resolveOptionalInput(config.mapping, env);
    Path resourcePath = resolveOptionalInput(config.resourceFile, env);

    boolean uploadMapping = false;
    if (config.mapping == null || config.mapping.isEmpty()) {
      out.println("crashlytics_upload: skipping mapping file upload (no R8 mapping file; minify is off or mappingFileUploadEnabled is false)");
    } else if (!Files.isRegularFile(mappingPath)) {
      out.println("crashlytics_upload: skipping mapping file upload (mapping file does not exist: " + mappingPath + ")");
    } else if (resourcePath == null || !Files.isRegularFile(resourcePath)) {
      out.println("crashlytics_upload: skipping mapping file upload (resource file does not exist: " + resourcePath + ")");
    } else {
      uploadMapping = true;
    }

    List<Path> symbolFiles = new ArrayList<>();
    if (config.symbols.isEmpty()) {
      out.println("crashlytics_upload: skipping symbol upload (no .symbols files; set split_debug_info = True on the flutter_application to generate them)");
    } else {
      for (String s : config.symbols) {
        Path p = resolveOptionalInput(s, env);
        if (p == null || !Files.isRegularFile(p)) {
          out.println("crashlytics_upload: skipping missing symbol file: " + (p != null ? p : s));
          continue;
        }
        if (!p.getFileName().toString().endsWith(".symbols")) {
          continue;
        }
        symbolFiles.add(p);
      }
      if (symbolFiles.isEmpty()) {
        out.println("crashlytics_upload: skipping symbol upload (no existing .symbols files)");
      }
    }

    if (!uploadMapping && symbolFiles.isEmpty()) {
      return 0;
    }

    String firebase = resolveFirebase(env, dryRun, windows);
    Path stagingDir = null;
    try {
      List<List<String>> commands = new ArrayList<>();
      if (uploadMapping) {
        commands.add(List.of(
            firebase,
            "crashlytics:mappingfile:upload",
            "--app=" + appId,
            "--resource-file=" + resourcePath.toString(),
            mappingPath.toString()));
      }
      if (!symbolFiles.isEmpty()) {
        stagingDir = Files.createTempDirectory(tempRoot(env), "rdf-crashlytics-symbols-");
        for (Path sym : symbolFiles) {
          Path dest = stagingDir.resolve(sym.getFileName().toString());
          if (Files.exists(dest)) {
            throw new Fail("duplicate symbol file name in staging directory: " + sym.getFileName());
          }
          Files.copy(sym, dest);
        }
        commands.add(List.of(
            firebase,
            "crashlytics:symbols:upload",
            "--app=" + appId,
            stagingDir.toString()));
      }

      for (List<String> cmd : commands) {
        out.println(formatCommand(cmd, windows));
        if (!dryRun) {
          int rc = runProcess(cmd, out, err);
          if (rc != 0) {
            throw new Fail("command exited with code " + rc + ": " + formatCommand(cmd, windows));
          }
        }
      }
    } finally {
      if (stagingDir != null) {
        deleteRecursively(stagingDir);
      }
    }
    return 0;
  }

  private static void printUsage(PrintStream out) {
    out.println("Usage: bazel run //:<app>_crashlytics_upload -- [options]");
    out.println();
    out.println("Options:");
    out.println("  --app <id>      Override the Firebase app id (default: google_app_id from the pin)");
    out.println("  --config <path> Upload manifest rlocation or path (default: Bazel-injected manifest)");
    out.println("  --dry-run       Print each Firebase CLI command without running it");
    out.println("  --help, -h      Print this help message");
  }

  static Path tempRoot(Map<String, String> env) throws IOException {
    String testTmp = env.get("TEST_TMPDIR");
    if (testTmp != null && !testTmp.isBlank()) {
      Path p = Paths.get(testTmp);
      Files.createDirectories(p);
      return p;
    }
    return Paths.get(System.getProperty("java.io.tmpdir"));
  }

  static void deleteRecursively(Path dir) {
    if (!Files.exists(dir)) return;
    try (Stream<Path> walk = Files.walk(dir)) {
      walk.sorted(Comparator.reverseOrder()).forEach(p -> {
        try {
          Files.deleteIfExists(p);
        } catch (IOException ignored) {
        }
      });
    } catch (IOException ignored) {
    }
  }

  /**
   * Resolves the Firebase CLI executable from `FIREBASE_CLI` or `PATH`.
   *
   * <p>When `dryRun` is true and `FIREBASE_CLI` is unset, falls back to `firebase` (or
   * `firebase.cmd` on Windows) so `--dry-run` works on machines without firebase-tools installed.
   */
  static String resolveFirebase(Map<String, String> env, boolean dryRun, boolean windows) {
    String explicit = env.get("FIREBASE_CLI");
    if (explicit != null && !explicit.isBlank()) {
      Path p = Paths.get(explicit);
      if (!Files.isRegularFile(p) && windows) {
        String fname = p.getFileName() == null ? "" : p.getFileName().toString();
        if (!fname.contains(".")) {
          for (String ext : List.of(".cmd", ".bat", ".exe")) {
            Path cand = Paths.get(explicit + ext);
            if (Files.isRegularFile(cand)) {
              p = cand;
              break;
            }
          }
        }
      }
      if (!Files.isRegularFile(p)) {
        throw new Fail("FIREBASE_CLI points to `" + explicit + "`, which does not exist.\n" + INSTALL_INSTRUCTIONS);
      }
      if (!windows && !Files.isExecutable(p)) {
        throw new Fail("FIREBASE_CLI points to `" + explicit + "`, which is not executable.\n" + INSTALL_INSTRUCTIONS);
      }
      return p.toAbsolutePath().normalize().toString();
    }

    String pathEnv = env.get("PATH");
    if (pathEnv == null && windows) {
      for (Map.Entry<String, String> e : env.entrySet()) {
        if ("path".equalsIgnoreCase(e.getKey())) {
          pathEnv = e.getValue();
          break;
        }
      }
    }
    if (pathEnv != null && !pathEnv.isEmpty()) {
      String sep = windows ? ";" : ":";
      // On Windows, npm installs a POSIX shell script named `firebase` beside `firebase.cmd`;
      // check `.cmd`, `.bat`, `.exe` so CreateProcess never picks the shell script.
      List<String> candidates = windows
          ? List.of("firebase.cmd", "firebase.bat", "firebase.exe")
          : List.of("firebase");
      for (String rawDir : pathEnv.split(java.util.regex.Pattern.quote(sep), -1)) {
        String dir = rawDir.trim();
        if (dir.isEmpty()) continue;
        if (windows && dir.startsWith("\"") && dir.endsWith("\"") && dir.length() >= 2) {
          dir = dir.substring(1, dir.length() - 1);
        }
        Path base = Paths.get(dir);
        for (String cand : candidates) {
          Path p = base.resolve(cand);
          if (Files.isRegularFile(p) && (windows || Files.isExecutable(p))) {
            return p.toAbsolutePath().normalize().toString();
          }
        }
      }
    }

    if (dryRun) {
      return windows ? "firebase.cmd" : "firebase";
    }
    throw new Fail("`firebase` CLI not found on PATH (and FIREBASE_CLI is not set).\n" + INSTALL_INSTRUCTIONS);
  }

  private static int runProcess(List<String> cmd, PrintStream out, PrintStream err) throws Exception {
    ProcessBuilder pb = new ProcessBuilder(cmd);
    if (out == System.out && err == System.err) {
      pb.inheritIO();
      return pb.start().waitFor();
    }
    Process p = pb.start();
    Thread errPump = new Thread(() -> copyStream(p.getErrorStream(), err), "rdf-firebase-stderr");
    errPump.setDaemon(true);
    errPump.start();
    copyStream(p.getInputStream(), out);
    errPump.join();
    return p.waitFor();
  }

  private static void copyStream(InputStream in, OutputStream out) {
    try {
      in.transferTo(out);
      out.flush();
    } catch (IOException ignored) {
    }
  }

  static String formatCommand(List<String> cmd, boolean windows) {
    StringBuilder sb = new StringBuilder();
    for (int i = 0; i < cmd.size(); i++) {
      if (i > 0) sb.append(' ');
      sb.append(quoteArg(cmd.get(i), windows));
    }
    return sb.toString();
  }

  static String quoteArg(String arg, boolean windows) {
    if (!arg.isEmpty() && isPlainArg(arg, windows)) {
      return arg;
    }
    if (windows) {
      return "\"" + arg.replace("\"", "\\\"") + "\"";
    }
    return "'" + arg.replace("'", "'\\''") + "'";
  }

  private static boolean isPlainArg(String arg, boolean windows) {
    for (int i = 0; i < arg.length(); i++) {
      char c = arg.charAt(i);
      boolean ok = (c >= 'a' && c <= 'z')
          || (c >= 'A' && c <= 'Z')
          || (c >= '0' && c <= '9')
          || c == '_' || c == '.' || c == '/' || c == ':' || c == '=' || c == ',' || c == '@' || c == '+' || c == '-'
          || (windows && c == '\\');
      if (!ok) return false;
    }
    return true;
  }

  private static Path resolveOptionalInput(String pathOrRlocation, Map<String, String> env) throws IOException {
    if (pathOrRlocation == null || pathOrRlocation.isEmpty()) return null;
    return resolveRunfile(pathOrRlocation, env);
  }

  static Path resolveRunfile(String rlocation, Map<String, String> env) throws IOException {
    Path direct = Paths.get(rlocation);
    if (direct.isAbsolute()) return direct.normalize();

    List<String> keys = new ArrayList<>();
    keys.add(rlocation);
    if (!rlocation.startsWith("_main/")) {
      keys.add("_main/" + rlocation);
    }

    for (String envName : List.of("RUNFILES_DIR", "TEST_SRCDIR", "JAVA_RUNFILES")) {
      String dir = env.get(envName);
      if (dir == null || dir.isEmpty()) continue;
      for (String k : keys) {
        Path p = Paths.get(dir, k);
        if (Files.exists(p)) return p.toAbsolutePath().normalize();
      }
    }

    String manifest = env.get("RUNFILES_MANIFEST_FILE");
    if (manifest != null && !manifest.isEmpty() && Files.isRegularFile(Paths.get(manifest))) {
      for (String line : Files.readAllLines(Paths.get(manifest), StandardCharsets.UTF_8)) {
        String[] entry = parseManifestLine(line);
        if (entry == null) continue;
        for (String k : keys) {
          if (entry[0].equals(k)) {
            return Paths.get(entry[1]);
          }
        }
      }
    }

    if (Files.exists(direct)) return direct.toAbsolutePath().normalize();
    return direct;
  }

  private static String[] parseManifestLine(String line) {
    if (line.isEmpty()) return null;
    if (line.startsWith(" ")) {
      int sep = line.indexOf(' ', 1);
      if (sep <= 1) return null;
      return new String[] {unescapeManifest(line.substring(1, sep)), unescapeManifest(line.substring(sep + 1))};
    }
    int sep = line.indexOf(' ');
    if (sep <= 0) return null;
    return new String[] {line.substring(0, sep), line.substring(sep + 1)};
  }

  private static String unescapeManifest(String s) {
    StringBuilder sb = new StringBuilder(s.length());
    for (int i = 0; i < s.length(); i++) {
      char c = s.charAt(i);
      if (c == '\\' && i + 1 < s.length()) {
        char n = s.charAt(++i);
        if (n == 's') sb.append(' ');
        else if (n == 'n') sb.append('\n');
        else if (n == 'b') sb.append('\\');
        else sb.append(n);
      } else {
        sb.append(c);
      }
    }
    return sb.toString();
  }

  /** Minimal pure-JDK JSON parser for the upload manifest written by `rdf_crashlytics_upload_config`. */
  static Config parseConfig(String json) {
    JsonReader r = new JsonReader(json);
    Map<String, Object> obj = r.readObject();
    r.skipWs();
    if (!r.eof()) {
      throw new IllegalArgumentException("unexpected trailing characters in upload manifest");
    }
    String appId = asNullableString(obj.get("app_id"));
    String mapping = asNullableString(obj.get("mapping"));
    String resourceFile = asNullableString(obj.get("resource_file"));
    List<String> symbols = new ArrayList<>();
    Object rawSymbols = obj.get("symbols");
    if (rawSymbols instanceof List<?>) {
      for (Object item : (List<?>) rawSymbols) {
        String s = asNullableString(item);
        if (s != null) symbols.add(s);
      }
    }
    return new Config(appId, mapping, resourceFile, symbols);
  }

  private static String asNullableString(Object o) {
    if (o == null) return null;
    if (o instanceof String) return (String) o;
    throw new IllegalArgumentException("expected string or null in upload manifest, got " + o);
  }

  private static final class JsonReader {
    private final String s;
    private int i;

    JsonReader(String s) {
      this.s = s;
    }

    boolean eof() {
      return i >= s.length();
    }

    void skipWs() {
      while (i < s.length() && Character.isWhitespace(s.charAt(i))) i++;
    }

    char peek() {
      skipWs();
      if (eof()) throw new IllegalArgumentException("unexpected EOF in upload manifest");
      return s.charAt(i);
    }

    void expect(char c) {
      char got = peek();
      if (got != c) throw new IllegalArgumentException("expected '" + c + "', got '" + got + "' at " + i);
      i++;
    }

    Map<String, Object> readObject() {
      expect('{');
      Map<String, Object> map = new LinkedHashMap<>();
      if (peek() == '}') {
        i++;
        return map;
      }
      while (true) {
        String key = readString();
        expect(':');
        map.put(key, readValue());
        char next = peek();
        if (next == '}') {
          i++;
          return map;
        }
        expect(',');
      }
    }

    List<Object> readArray() {
      expect('[');
      List<Object> list = new ArrayList<>();
      if (peek() == ']') {
        i++;
        return list;
      }
      while (true) {
        list.add(readValue());
        char next = peek();
        if (next == ']') {
          i++;
          return list;
        }
        expect(',');
      }
    }

    Object readValue() {
      char c = peek();
      if (c == '"') return readString();
      if (c == '{') return readObject();
      if (c == '[') return readArray();
      if (c == 'n' && s.startsWith("null", i)) {
        i += 4;
        return null;
      }
      if (c == 't' && s.startsWith("true", i)) {
        i += 4;
        return Boolean.TRUE;
      }
      if (c == 'f' && s.startsWith("false", i)) {
        i += 5;
        return Boolean.FALSE;
      }
      throw new IllegalArgumentException("unsupported JSON value at " + i);
    }

    String readString() {
      expect('"');
      StringBuilder sb = new StringBuilder();
      while (i < s.length()) {
        char c = s.charAt(i++);
        if (c == '"') return sb.toString();
        if (c == '\\') {
          if (i >= s.length()) throw new IllegalArgumentException("unterminated escape in upload manifest");
          char e = s.charAt(i++);
          switch (e) {
            case '"': case '\\': case '/': sb.append(e); break;
            case 'b': sb.append('\b'); break;
            case 'f': sb.append('\f'); break;
            case 'n': sb.append('\n'); break;
            case 'r': sb.append('\r'); break;
            case 't': sb.append('\t'); break;
            case 'u':
              if (i + 4 > s.length()) throw new IllegalArgumentException("bad \\u escape in upload manifest");
              sb.append((char) Integer.parseInt(s.substring(i, i + 4), 16));
              i += 4;
              break;
            default: throw new IllegalArgumentException("bad escape \\" + e + " in upload manifest");
          }
        } else {
          sb.append(c);
        }
      }
      throw new IllegalArgumentException("unterminated string in upload manifest");
    }
  }
}
