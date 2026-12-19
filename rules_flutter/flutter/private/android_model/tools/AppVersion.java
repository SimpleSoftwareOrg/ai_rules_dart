// The app's versionCode and versionName, known only when the build runs: the pin records Flutter's
// markers where the app's Gradle file takes `flutter.versionCode` and `flutter.versionName`, and the
// app's version file (`FlutterApplicationInfo.version_file`: the flag, the `build_name` and
// `build_number` of `flutter_application`, or the pubspec's `version:`) fills them in. One action
// resolves and checks them (`appversion`); the files that carry them read its result (the merged
// manifest, `versiontext` for BuildConfig and the manifests of split APKs). Pure JDK.
package rules_flutter.android;

import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

final class AppVersion {
  /** The largest versionCode Google Play takes. */
  static final long MAX_CODE = 2100000000L;

  /** A resolved version; a field is null when the app's variant has no such value. */
  static final class Resolved {
    final Long code;
    final String name;

    Resolved(Long code, String name) {
      this.code = code;
      this.name = name;
    }

    /** The versionCode of an APK whose code is `offset` above the app's (`1000 * n` per ABI), or null. */
    Long code(long offset) {
      if (code == null) return offset == 0 ? null : offset + 1;
      return code + offset;
    }
  }

  /**
   * `appversion --version-file f --out f [--code N | --code-from-version [--max-offset N]] [--name
   * text --name-marker marker]`: the versionCode and versionName of the app, written as `code=N` and
   * `name=text` lines (a line is absent when the variant has no such value).
   *
   * `--code-from-version` takes the code from the version file's build number (1 without one);
   * `--max-offset` is the largest per-ABI offset an APK of the app adds (`1000 * n` with
   * `split_per_abi`): the build number plus it must not exceed `MAX_CODE` either. `--code` is a
   * literal of the app's Gradle file. The marker in `--name` becomes the version file's
   * build name (`1.0` without one); the rest of it (a flavor's `versionNameSuffix`) stays.
   */
  static int resolve(List<String> args, PrintStream err) throws IOException {
    ToolArgs a = new ToolArgs(args, List.of("--code-from-version"));
    Map<String, String> version = json(Files.readString(Paths.get(a.one("--version-file")), StandardCharsets.UTF_8));
    Long code = null;
    if (a.has("--code-from-version")) {
      String number = version.getOrDefault("build_number", "");
      code = number.isEmpty() ? Long.valueOf(1) : parseCode(number);
      if (code == null) {
        err.println("rules_flutter: the Android app's versionCode is its build number, and `" + number
            + "` is not a whole number from 1 to " + MAX_CODE + ". The build number is"
            + " --@rules_flutter//flutter:build_number when set, else `build_number` of the"
            + " flutter_application, else the part after `+` of the pubspec's `version:`.");
        return 1;
      }
      long maxOffset = a.has("--max-offset") ? Long.parseLong(a.one("--max-offset")) : 0;
      if (code + maxOffset > MAX_CODE) {
        err.println("rules_flutter: the Android app's build number " + code + " is too large: with `split_per_abi`"
            + " the APK of one ABI has versionCode " + maxOffset + " + the build number, and Google Play takes"
            + " at most " + MAX_CODE + ", so the build number must be at most " + (MAX_CODE - maxOffset) + ".");
        return 1;
      }
    } else if (a.has("--code")) {
      code = Long.parseLong(a.one("--code"));
    }
    String name = a.opt("--name");
    if (name != null) {
      String marker = a.opt("--name-marker");
      if (marker != null && !marker.isEmpty() && name.contains(marker)) {
        String buildName = version.getOrDefault("build_name", "");
        name = name.replace(marker, buildName.isEmpty() ? "1.0" : buildName);
      }
      if (name.indexOf('\n') >= 0 || name.indexOf('\r') >= 0) {
        err.println("rules_flutter: the Android app's versionName `" + name.replace("\n", "\\n").replace("\r", "\\r")
            + "` has a line break");
        return 1;
      }
    }
    StringBuilder out = new StringBuilder();
    if (code != null) out.append("code=").append(code).append('\n');
    if (name != null) out.append("name=").append(name).append('\n');
    Files.writeString(Paths.get(a.one("--out")), out.toString(), StandardCharsets.UTF_8);
    return 0;
  }

  /**
   * `versiontext --version f --template f --out f`: the template with `@VERSION_CODE@` replaced by
   * the app's versionCode (1 when the variant has none) and `@VERSION_NAME@` by its versionName as
   * the body of a Java string literal (empty when the variant has none).
   */
  static int text(List<String> args, PrintStream err) throws IOException {
    ToolArgs a = new ToolArgs(args, List.of());
    Resolved v = read(Paths.get(a.one("--version")));
    String text = Files.readString(Paths.get(a.one("--template")), StandardCharsets.UTF_8);
    text = text.replace("@VERSION_CODE@", String.valueOf(v.code == null ? 1 : v.code))
        .replace("@VERSION_NAME@", javaString(v.name == null ? "" : v.name));
    Files.writeString(Paths.get(a.one("--out")), text, StandardCharsets.UTF_8);
    return 0;
  }

  /** What `appversion` wrote. */
  static Resolved read(Path path) throws IOException {
    Long code = null;
    String name = null;
    for (String line : Files.readAllLines(path, StandardCharsets.UTF_8)) {
      if (line.startsWith("code=")) code = Long.parseLong(line.substring(5));
      else if (line.startsWith("name=")) name = line.substring(5);
    }
    return new Resolved(code, name);
  }

  /** A build number as a versionCode: digits only, from 1 to `MAX_CODE`; null otherwise. */
  static Long parseCode(String number) {
    if (number.isEmpty() || number.length() > 12) return null;
    for (int i = 0; i < number.length(); i++) {
      char c = number.charAt(i);
      if (c < '0' || c > '9') return null;
    }
    long n = Long.parseLong(number);
    return n >= 1 && n <= MAX_CODE ? n : null;
  }

  /** The body of a Java string literal that holds `s`. */
  static String javaString(String s) {
    StringBuilder b = new StringBuilder();
    for (int i = 0; i < s.length(); i++) {
      char c = s.charAt(i);
      if (c == '"' || c == '\\') b.append('\\').append(c);
      else if (c < 0x20) b.append(String.format("\\u%04x", (int) c));
      else b.append(c);
    }
    return b.toString();
  }

  /** A JSON object whose values are strings (the version file), as a map. */
  static Map<String, String> json(String text) {
    Map<String, String> out = new LinkedHashMap<>();
    int[] at = {skip(text, 0)};
    expect(text, at, '{');
    if (peek(text, at) == '}') {
      at[0]++;
      return out;
    }
    while (true) {
      String key = string(text, at);
      expect(text, at, ':');
      out.put(key, string(text, at));
      char c = peek(text, at);
      at[0]++;
      if (c == '}') return out;
      if (c != ',') throw new IllegalArgumentException("version file: `,` or `}` expected at " + (at[0] - 1));
    }
  }

  private static int skip(String t, int i) {
    while (i < t.length() && Character.isWhitespace(t.charAt(i))) i++;
    return i;
  }

  private static char peek(String t, int[] at) {
    at[0] = skip(t, at[0]);
    if (at[0] >= t.length()) throw new IllegalArgumentException("version file: unexpected end");
    return t.charAt(at[0]);
  }

  private static void expect(String t, int[] at, char c) {
    if (peek(t, at) != c) throw new IllegalArgumentException("version file: `" + c + "` expected at " + at[0]);
    at[0]++;
  }

  private static String string(String t, int[] at) {
    expect(t, at, '"');
    StringBuilder b = new StringBuilder();
    int i = at[0];
    while (true) {
      if (i >= t.length()) throw new IllegalArgumentException("version file: unterminated string");
      char c = t.charAt(i++);
      if (c == '"') break;
      if (c != '\\') {
        b.append(c);
        continue;
      }
      char e = t.charAt(i++);
      switch (e) {
        case 'b': b.append('\b'); break;
        case 'f': b.append('\f'); break;
        case 'n': b.append('\n'); break;
        case 'r': b.append('\r'); break;
        case 't': b.append('\t'); break;
        case 'u': b.append((char) Integer.parseInt(t.substring(i, i + 4), 16)); i += 4; break;
        default: b.append(e);
      }
    }
    at[0] = i;
    return b.toString();
  }
}
