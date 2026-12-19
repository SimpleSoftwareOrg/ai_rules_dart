// The pin step: `bazel run //:android_pin`.
//
// Runs the app's own Gradle wrapper once, with the init script that dumps the model, and writes the pin
// file (android_model.json) beside the app's pubspec. Gradle evaluates the build files and resolves the
// Maven graph; nothing is compiled. The stock tools a Flutter Android developer has are needed (JDK,
// Android SDK, a Flutter SDK that has run `flutter pub get`), and the network for what Gradle has not
// resolved before. A build needs none of them.
package rules_flutter.android;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

public final class Pin {
  private static void die(String message) {
    System.err.println("android_pin: " + message);
    System.exit(1);
  }

  /**
   * The pin file without its `lock_packages`, the lock's packages and versions: `--check` leaves them
   * out, since a change to a package that is Dart only needs no new pin (the build reads the list only
   * to say why a plugin differs from the pin). A pin written before the list existed compares equal to
   * one with it.
   */
  static String withoutLockPackages(String json) {
    String inner = json.replaceFirst("(?m)^    \"lock_packages\": \\[[^\\]]*\\],\n", "");
    return inner.equals(json) ? json.replaceFirst(",\n    \"lock_packages\": \\[[^\\]]*\\]\n", "\n") : inner;
  }

  /**
   * Returns a parsed pin model normalized for `--check`: `lock_packages` is dropped, and the
   * signing configuration `name` of non-debuggable variants is omitted so `--check` passes with
   * and without `android/key.properties` when Gradle selects between `release` and `debug`.
   */
  @SuppressWarnings("unchecked")
  static Object comparableModel(String json) {
    Object root = new JsonParser(json).parse();
    if (!(root instanceof Map<?, ?>)) return root;
    Map<String, Object> map = (Map<String, Object>) root;
    map.remove("lock_packages");
    Object rawProjects = map.get("projects");
    if (rawProjects instanceof Map<?, ?>) {
      Map<?, ?> projects = (Map<?, ?>) rawProjects;
      for (Object rawProject : projects.values()) {
        if (!(rawProject instanceof Map<?, ?>)) continue;
        Map<?, ?> project = (Map<?, ?>) rawProject;
        Object rawVariants = project.get("variants");
        if (!(rawVariants instanceof Map<?, ?>)) continue;
        Map<?, ?> variants = (Map<?, ?>) rawVariants;
        for (Object rawVariant : variants.values()) {
          if (!(rawVariant instanceof Map<?, ?>)) continue;
          Map<?, ?> variant = (Map<?, ?>) rawVariant;
          if (!Boolean.FALSE.equals(variant.get("debuggable"))) continue;
          Object rawSigning = variant.get("signing");
          if (rawSigning instanceof Map<?, ?>) {
            ((Map<String, Object>) rawSigning).remove("name");
          }
        }
      }
    }
    return map;
  }

  static boolean sameForCheck(String currentJson, String committedJson) {
    try {
      return comparableModel(currentJson).equals(comparableModel(committedJson));
    } catch (IllegalArgumentException e) {
      return false;
    }
  }

  private static final class JsonParser {
    private final String s;
    private int i = 0;

    JsonParser(String s) {
      this.s = s;
    }

    Object parse() {
      Object v = readValue();
      skipWs();
      if (i != s.length()) throw new IllegalArgumentException("trailing JSON content at " + i);
      return v;
    }

    private void skipWs() {
      while (i < s.length()) {
        char c = s.charAt(i);
        if (c == ' ' || c == '\n' || c == '\r' || c == '\t') i++;
        else break;
      }
    }

    private Object readValue() {
      skipWs();
      if (i >= s.length()) throw new IllegalArgumentException("unexpected end of JSON");
      char c = s.charAt(i);
      if (c == '{') return readObject();
      if (c == '[') return readArray();
      if (c == '"') return readString();
      if (c == 't' && s.startsWith("true", i)) { i += 4; return Boolean.TRUE; }
      if (c == 'f' && s.startsWith("false", i)) { i += 5; return Boolean.FALSE; }
      if (c == 'n' && s.startsWith("null", i)) { i += 4; return null; }
      return readNumber();
    }

    private Map<String, Object> readObject() {
      i++; // '{'
      Map<String, Object> out = new TreeMap<>();
      skipWs();
      if (i < s.length() && s.charAt(i) == '}') { i++; return out; }
      while (true) {
        skipWs();
        if (i >= s.length() || s.charAt(i) != '"') throw new IllegalArgumentException("expected key at " + i);
        String key = readString();
        skipWs();
        if (i >= s.length() || s.charAt(i) != ':') throw new IllegalArgumentException("expected ':' at " + i);
        i++;
        out.put(key, readValue());
        skipWs();
        if (i >= s.length()) throw new IllegalArgumentException("unterminated object");
        char c = s.charAt(i++);
        if (c == '}') return out;
        if (c != ',') throw new IllegalArgumentException("expected ',' or '}' at " + (i - 1));
      }
    }

    private List<Object> readArray() {
      i++; // '['
      List<Object> out = new ArrayList<>();
      skipWs();
      if (i < s.length() && s.charAt(i) == ']') { i++; return out; }
      while (true) {
        out.add(readValue());
        skipWs();
        if (i >= s.length()) throw new IllegalArgumentException("unterminated array");
        char c = s.charAt(i++);
        if (c == ']') return out;
        if (c != ',') throw new IllegalArgumentException("expected ',' or ']' at " + (i - 1));
      }
    }

    private String readString() {
      i++; // '"'
      StringBuilder out = new StringBuilder();
      while (i < s.length()) {
        char c = s.charAt(i++);
        if (c == '"') return out.toString();
        if (c == '\\') {
          if (i >= s.length()) throw new IllegalArgumentException("unterminated escape");
          char e = s.charAt(i++);
          switch (e) {
            case '"': case '\\': case '/': out.append(e); break;
            case 'b': out.append('\b'); break;
            case 'f': out.append('\f'); break;
            case 'n': out.append('\n'); break;
            case 'r': out.append('\r'); break;
            case 't': out.append('\t'); break;
            case 'u':
              if (i + 4 > s.length()) throw new IllegalArgumentException("bad unicode escape");
              out.append((char) Integer.parseInt(s.substring(i, i + 4), 16));
              i += 4;
              break;
            default: throw new IllegalArgumentException("bad escape \\" + e);
          }
        } else {
          out.append(c);
        }
      }
      throw new IllegalArgumentException("unterminated string");
    }

    private String readNumber() {
      int start = i;
      if (i < s.length() && s.charAt(i) == '-') i++;
      int digits = i;
      while (i < s.length() && Character.isDigit(s.charAt(i))) i++;
      if (i == digits) throw new IllegalArgumentException("unexpected token at " + start);
      if (i < s.length() && s.charAt(i) == '.') {
        i++;
        while (i < s.length() && Character.isDigit(s.charAt(i))) i++;
      }
      if (i < s.length() && (s.charAt(i) == 'e' || s.charAt(i) == 'E')) {
        i++;
        if (i < s.length() && (s.charAt(i) == '+' || s.charAt(i) == '-')) i++;
        int exp = i;
        while (i < s.length() && Character.isDigit(s.charAt(i))) i++;
        if (i == exp) throw new IllegalArgumentException("invalid exponent at " + start);
      }
      return s.substring(start, i);
    }
  }

  /**
   * `-I <script>` for each init script the pin target names (`init_scripts`), as absolute paths, in the
   * order given: Gradle applies them after the rules' own. Fails naming a script that is not a file.
   */
  static List<String> extraInitArgs(List<String> scripts) {
    List<String> out = new ArrayList<>();
    for (String script : scripts) {
      Path path = Paths.get(script).toAbsolutePath().normalize();
      if (!Files.isRegularFile(path)) {
        throw new IllegalArgumentException("init_scripts: " + path + " is not a file");
      }
      out.add("-I");
      out.add(path.toString());
    }
    return out;
  }

  /** {@link PinVersion#open}, or the pin fails with its message (a read-only file, say). */
  private static PinVersion openVersion(Path local) {
    try {
      return PinVersion.open(local);
    } catch (IOException e) {
      die(e.getMessage());
      throw new AssertionError();
    }
  }

  public static void main(String[] args) throws Exception {
    String app = ".";
    String out = "android_model.json";
    String variants = "";
    String fallback = "";
    String ignoredPlugins = "";
    String ignoredTasks = "";
    String init = null;
    String pubGetHelper = null;
    String cliInfo = null;
    boolean check = false;
    List<String> gradleArgs = new ArrayList<>();
    List<String> extraInits = new ArrayList<>();
    for (int i = 0; i < args.length; i++) {
      switch (args[i]) {
        case "--app": app = args[++i]; break;
        case "--out": out = args[++i]; break;
        case "--variants": variants = args[++i]; break;
        case "--fallback": fallback = args[++i]; break;
        case "--ignored-plugins": ignoredPlugins = args[++i]; break;
        case "--ignored-tasks": ignoredTasks = args[++i]; break;
        case "--init": init = args[++i]; break;
        case "--pub-get-helper": pubGetHelper = args[++i]; break;
        case "--cli-info": cliInfo = args[++i]; break;
        case "--init-extra": extraInits.add(args[++i]); break;
        case "--check": check = true; break;
        case "--": gradleArgs.addAll(Arrays.asList(args).subList(i + 1, args.length)); i = args.length; break;
        default: die("unknown argument " + args[i] + " (known: --check, --variants a,b, -- <gradle arguments>; the pin target passes --app, --out, --init, --pub-get-helper, --cli-info, --init-extra, --fallback, --ignored-plugins and --ignored-tasks)");
      }
    }
    List<String> extraInitArgs = List.of();
    try {
      extraInitArgs = extraInitArgs(extraInits);
    } catch (IllegalArgumentException e) {
      die(e.getMessage());
    }
    String ws = System.getenv("BUILD_WORKSPACE_DIRECTORY");
    if (ws == null) die("run this with `bazel run`");
    Path initScript = Paths.get(init).toAbsolutePath().normalize();
    Path appDir = Paths.get(ws).resolve(app).normalize();
    Path android = appDir.resolve("android");
    boolean windows = System.getProperty("os.name").toLowerCase().contains("windows");
    Path gradlew = android.resolve(windows ? "gradlew.bat" : "gradlew");
    if (!Files.isRegularFile(android.resolve("settings.gradle")) && !Files.isRegularFile(android.resolve("settings.gradle.kts"))) {
      die(android + " is not a Gradle project. The Android side is built from the app's stock Android project: create it with `flutter create --platforms=android .` in " + appDir);
    }
    Path local = android.resolve("local.properties");
    // `flutter pub get` writes what Gradle reads: the SDK paths, and the plugin list when there are plugins.
    Path config = appDir.resolve(".dart_tool").resolve("package_config.json");
    if ((!Files.isRegularFile(local) || !Files.isRegularFile(config)) && !check && pubGetHelper != null) {
      List<String> pubCmd = new ArrayList<>();
      pubCmd.add(Paths.get(pubGetHelper).toAbsolutePath().normalize().toString());
      pubCmd.add("--app-dir");
      pubCmd.add(appDir.toString());
      if (cliInfo != null) {
        pubCmd.add("--cli-info");
        pubCmd.add(Paths.get(cliInfo).toAbsolutePath().normalize().toString());
      }
      int pubRc = new ProcessBuilder(pubCmd).inheritIO().start().waitFor();
      if (pubRc != 0) System.exit(pubRc);
    }
    if (!Files.isRegularFile(local) || !Files.isRegularFile(config)) {
      die("run `flutter pub get` in " + appDir + " first: Gradle reads the plugin list and the SDK paths it writes");
    }
    if (!Files.isRegularFile(gradlew)) {
      // A stock project does not check the wrapper in; the Flutter tool copies it from its cache on
      // the first build. Do the same.
      java.util.Properties p = new java.util.Properties();
      try (java.io.InputStream in = Files.newInputStream(local)) {
        p.load(in);
      }
      Path cache = Paths.get(String.valueOf(p.getProperty("flutter.sdk")), "bin", "cache", "artifacts", "gradle_wrapper");
      if (!Files.isRegularFile(cache.resolve("gradlew"))) {
        die(android + " has no Gradle wrapper and " + cache + " has none to copy; run `flutter build apk --config-only` once");
      }
      for (String f : List.of("gradlew", "gradlew.bat", "gradle/wrapper/gradle-wrapper.jar")) {
        Path to = android.resolve(f);
        if (!Files.exists(to)) {
          Files.createDirectories(to.getParent());
          Files.copy(cache.resolve(f), to, java.nio.file.StandardCopyOption.COPY_ATTRIBUTES);
        }
      }
      gradlew.toFile().setExecutable(true);
    }
    Path target = appDir.resolve(out);
    Path tmp = target.resolveSibling(target.getFileName() + ".tmp");
    Files.deleteIfExists(tmp);
    List<String> cmd = new ArrayList<>(List.of(
        gradlew.toString(), "-q", "-I", initScript.toString(), "rdfAndroidModel", "--no-configuration-cache",
        "-Prdf.out=" + tmp, "-Prdf.workspace=" + Paths.get(ws).toAbsolutePath().normalize()));
    cmd.addAll(extraInitArgs);
    if (!variants.isEmpty()) cmd.add("-Prdf.variants=" + variants);
    if (!fallback.isEmpty()) cmd.add("-Prdf.fallback=" + fallback);
    if (!ignoredPlugins.isEmpty()) cmd.add("-Prdf.ignored_plugins=" + ignoredPlugins);
    if (!ignoredTasks.isEmpty()) cmd.add("-Prdf.ignored_tasks=" + ignoredTasks);
    cmd.addAll(gradleArgs);
    ProcessBuilder pb = new ProcessBuilder(cmd).directory(android.toFile()).inheritIO();
    int rc;
    // An app made with an older template reads its version from local.properties: the run sees the
    // markers there (see PinVersion.java), and the file gets its own bytes back.
    try (PinVersion version = openVersion(local)) {
      rc = pb.start().waitFor();
    }
    if (rc != 0 || !Files.isRegularFile(tmp) || Files.size(tmp) == 0) {
      Files.deleteIfExists(tmp);
      die("Gradle failed (exit " + rc + "); the pin file was not changed");
    }
    for (String script : List.of("build.gradle", "build.gradle.kts")) {
      Path appScript = android.resolve("app").resolve(script);
      if (!Files.isRegularFile(appScript)) continue;
      String warning = PinVersion.warning(Files.readString(tmp), Files.readString(appScript), appDir.relativize(appScript).toString());
      if (warning != null) System.err.println(warning);
    }
    if (check) {
      boolean same = Files.isRegularFile(target)
          && sameForCheck(Files.readString(tmp), Files.readString(target));
      Files.delete(tmp);
      if (!same) die(target + " is not what Gradle gives now; run the pin target without --check and commit the result");
      System.out.println("android_pin: " + target + " is current");
      return;
    }
    boolean changed = !Files.isRegularFile(target) || Files.mismatch(tmp, target) != -1;
    Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
    new File(target.toString()).setReadable(true, false);
    System.out.println("android_pin: " + (changed ? "wrote " : "unchanged: ") + target + (changed ? "; check it in" : ""));
  }
}
