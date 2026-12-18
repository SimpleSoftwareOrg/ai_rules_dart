// What `appversion` and `versiontext` make of the app's version file and the pinned templates: the
// markers filled in, a flavor's suffix kept, a literal of the Gradle file kept, the per-ABI offset,
// and a build number that is no versionCode refused with a message.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

public final class AppVersionTest {
  private static final List<String> failures = new ArrayList<>();
  private static Path dir;

  private static void check(boolean ok, String message) {
    if (!ok) failures.add(message);
  }

  private static final String MARKER = "@pubspec.version@";

  /** Runs `appversion` on a version file; returns the exit code and fills `out` with what it wrote or said. */
  private static int resolve(String versionJson, StringBuilder out, String... args) throws Exception {
    Path version = Files.createTempFile(dir, "version", ".json");
    Files.writeString(version, versionJson, StandardCharsets.UTF_8);
    Path result = Files.createTempFile(dir, "resolved", ".txt");
    List<String> a = new ArrayList<>(List.of("--version-file", version.toString(), "--out", result.toString()));
    a.addAll(List.of(args));
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    int code = AppVersion.resolve(a, new PrintStream(err, true, StandardCharsets.UTF_8));
    out.append(code == 0 ? Files.readString(result, StandardCharsets.UTF_8) : err.toString(StandardCharsets.UTF_8));
    return code;
  }

  private static void resolves(String what, String versionJson, String expected, String... args) throws Exception {
    StringBuilder out = new StringBuilder();
    int code = resolve(versionJson, out, args);
    check(code == 0 && out.toString().equals(expected), what + ": expected <" + expected + ">, got " + code + " <" + out + ">");
  }

  private static void refuses(String what, String versionJson, String... args) throws Exception {
    StringBuilder out = new StringBuilder();
    int code = resolve(versionJson, out, args);
    check(code == 1 && out.toString().contains("not a whole number from 1 to 2100000000"), what + ": expected a refusal, got " + code + " <" + out + ">");
  }

  public static void main(String[] args) throws Exception {
    String tmp = System.getenv("TEST_TMPDIR");
    dir = tmp == null ? Files.createTempDirectory("appversion") : Files.createTempDirectory(Path.of(tmp), "appversion");
    String template = "{\"build_name\": \"1.4.0\", \"build_number\": \"456\"}";

    // The template of `flutter create`: both `--flag value` and `--flag=value` (worker-safe against @-arg parsing).
    resolves("flag or pubspec", template, "code=456\nname=1.4.0\n", "--code-from-version", "--name", MARKER, "--name-marker", MARKER);
    resolves("equals flags with @ marker", template, "code=456\nname=1.4.0\n", "--code-from-version", "--name=" + MARKER, "--name-marker=" + MARKER);
    resolves("equals flags suffix", template, "code=456\nname=1.4.0-dev\n", "--code-from-version", "--name=" + MARKER + "-dev", "--name-marker=" + MARKER);
    // Reject value passed to boolean flag.
    boolean rejectedBooleanValue = false;
    try {
      resolve(template, new StringBuilder(), "--code-from-version=true");
    } catch (IllegalArgumentException expected) {
      rejectedBooleanValue = expected.getMessage().contains("boolean flag takes no value");
    }
    check(rejectedBooleanValue, "expected --code-from-version=true to reject value on boolean flag");
    // A flavor's versionNameSuffix stays.
    resolves("suffix", template, "code=456\nname=1.4.0-dev\n", "--code-from-version", "--name", MARKER + "-dev", "--name-marker", MARKER);
    // Literals of the Gradle file win.
    resolves("literals", template, "code=7\nname=2.0\n", "--code", "7", "--name", "2.0", "--name-marker", MARKER);
    // No version anywhere: code 1, name 1.0.
    resolves("no version", "{\"build_name\": \"\", \"build_number\": \"\"}", "code=1\nname=1.0\n", "--code-from-version", "--name", MARKER, "--name-marker", MARKER);
    // A variant without a versionName and without a versionCode.
    resolves("none", template, "", new String[0]);
    // Escapes of the JSON writers (Starlark's json.encode, Dart's jsonEncode).
    resolves("escapes", "{\"build_number\":\"12\",\"build_name\":\"1.0 \\\"\\u00e9\\\\\"}", "code=12\nname=1.0 \"é\\\n", "--code-from-version", "--name", MARKER, "--name-marker", MARKER);
    resolves("leading zeros", "{\"build_name\": \"1\", \"build_number\": \"007\"}", "code=7\n", "--code-from-version");
    resolves("largest", "{\"build_name\": \"1\", \"build_number\": \"2100000000\"}", "code=2100000000\n", "--code-from-version");
    // A literal code does not read the build number, whatever it is.
    resolves("unused number", "{\"build_name\": \"1\", \"build_number\": \"abc\"}", "code=3\n", "--code", "3");

    // With `split_per_abi`, the largest per-ABI code must stay within Play's limit too.
    resolves("largest with x86_64", "{\"build_name\": \"1\", \"build_number\": \"2099996000\"}", "code=2099996000\n", "--code-from-version", "--max-offset", "4000");
    StringBuilder over = new StringBuilder();
    int overCode = resolve("{\"build_name\": \"1\", \"build_number\": \"2099996001\"}", over, "--code-from-version", "--max-offset", "4000");
    check(overCode == 1 && over.toString().contains("at most 2099996000") && over.toString().contains("2100000000"), "build number over the per-ABI limit: " + overCode + " <" + over + ">");
    resolves("no split, largest", "{\"build_name\": \"1\", \"build_number\": \"2099996001\"}", "code=2099996001\n", "--code-from-version", "--max-offset", "0");

    refuses("letters", "{\"build_name\": \"1\", \"build_number\": \"12a\"}", "--code-from-version");
    refuses("zero", "{\"build_name\": \"1\", \"build_number\": \"0\"}", "--code-from-version");
    refuses("too large", "{\"build_name\": \"1\", \"build_number\": \"2100000001\"}", "--code-from-version");
    refuses("negative", "{\"build_name\": \"1\", \"build_number\": \"-5\"}", "--code-from-version");
    refuses("dotted", "{\"build_name\": \"1\", \"build_number\": \"1.2\"}", "--code-from-version");

    // The per-ABI offset: 1000 * n above the app's code, or above 1 when the variant has none.
    check(new AppVersion.Resolved(456L, null).code(2000) == 2456L, "offset of a code");
    check(new AppVersion.Resolved(null, null).code(4000) == 4001L, "offset without a code");
    check(new AppVersion.Resolved(null, null).code(0) == null, "no code, no offset");

    // `versiontext`: BuildConfig's fields.
    Path resolved = Files.createTempFile(dir, "resolved", ".txt");
    Files.writeString(resolved, "code=456\nname=1.4.0 \"b\"\n", StandardCharsets.UTF_8);
    Path in = Files.createTempFile(dir, "in", ".java");
    Files.writeString(in, "int VERSION_CODE = @VERSION_CODE@;\nString VERSION_NAME = \"@VERSION_NAME@\";\n", StandardCharsets.UTF_8);
    Path out = Files.createTempFile(dir, "out", ".java");
    check(AppVersion.text(List.of("--version", resolved.toString(), "--template", in.toString(), "--out", out.toString()), System.err) == 0, "versiontext runs");
    String text = Files.readString(out, StandardCharsets.UTF_8);
    check(text.equals("int VERSION_CODE = 456;\nString VERSION_NAME = \"1.4.0 \\\"b\\\"\";\n"), "versiontext: " + text);
    Files.writeString(resolved, "", StandardCharsets.UTF_8);
    AppVersion.text(List.of("--version", resolved.toString(), "--template", in.toString(), "--out", out.toString()), System.err);
    text = Files.readString(out, StandardCharsets.UTF_8);
    check(text.equals("int VERSION_CODE = 1;\nString VERSION_NAME = \"\";\n"), "versiontext without a version: " + text);

    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok");
  }
}
