// The Gradle plugins the pin accepts without a setting (`rdfKnownPlugins` of model.init.gradle), and
// the pin's error for any other plugin; checked on every host. gradle_plugins_doc_test.sh (a
// pre-commit hook) compares the list with the table of docs/android-model.md.
package rules_flutter.android;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.List;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class GradlePluginsTest {
  private static int failures = 0;

  private static void expect(String name, boolean ok) {
    if (!ok) {
      System.err.println("FAIL: " + name);
      failures++;
    }
  }

  /** A data file by its runfiles path, with or without a runfiles tree (Windows). */
  private static Path runfile(String rlocation) throws IOException {
    for (String env : new String[] {"RUNFILES_DIR", "TEST_SRCDIR", "JAVA_RUNFILES"}) {
      String dir = System.getenv(env);
      if (dir != null && Files.isRegularFile(Paths.get(dir, rlocation))) return Paths.get(dir, rlocation);
    }
    String manifest = System.getenv("RUNFILES_MANIFEST_FILE");
    if (manifest != null) {
      for (String line : Files.readAllLines(Paths.get(manifest), StandardCharsets.UTF_8)) {
        if (line.startsWith(rlocation + " ")) return Paths.get(line.substring(rlocation.length() + 1));
      }
    }
    throw new IOException("no runfile " + rlocation);
  }

  /** The quoted entries of `ext.rdfKnownPlugins = [ ... ]`, comments left out. */
  static TreeSet<String> knownPlugins(String script) {
    int start = script.indexOf("ext.rdfKnownPlugins = [");
    int end = script.indexOf("\n]\n", start);
    if (start < 0 || end < 0) throw new IllegalStateException("model.init.gradle has no `ext.rdfKnownPlugins = [ ... ]`");
    TreeSet<String> out = new TreeSet<>();
    for (String line : script.substring(start, end).split("\n")) {
      String code = line.replaceFirst("//.*$", "");
      Matcher m = Pattern.compile("'([^']+)'").matcher(code);
      while (m.find()) out.add(m.group(1));
    }
    return out;
  }

  static boolean matches(TreeSet<String> known, String cls) {
    for (String k : known) {
      if (cls.equals(k) || (k.endsWith(".") && cls.startsWith(k))) return true;
    }
    return false;
  }

  public static void main(String[] args) throws IOException {
    String script = Files.readString(runfile(args[0]), StandardCharsets.UTF_8);
    TreeSet<String> known = knownPlugins(script);
    expect("the list is read", known.contains("com.google.gms.googleservices.GoogleServicesPlugin"));
    for (String cls : List.of(
        "de.mannodermaus.gradle.plugins.junit5.AndroidJUnitPlatformPlugin",
        "org.jlleitschuh.gradle.ktlint.KtlintPlugin",
        "org.jlleitschuh.gradle.ktlint.KtlintBasePlugin",
        "kotlinx.kover.gradle.plugin.KoverGradlePlugin",
        "io.gitlab.arturbosch.detekt.DetektPlugin",
        "dev.detekt.gradle.plugin.DetektBasePlugin",
        "com.diffplug.gradle.spotless.SpotlessPlugin",
        "org.jetbrains.dokka.gradle.DokkaPlugin",
        "com.github.benmanes.gradle.versions.VersionsPlugin",
        "com.github.triplet.gradle.play.PlayPublisherPlugin")) {
      expect("accepted without a setting: " + cls, matches(known, cls));
    }
    for (String cls : List.of(
        "io.sentry.android.gradle.SentryPlugin",
        "com.google.android.gms.oss.licenses.plugin.OssLicensesPlugin",
        "io.github.detekt.gradle.DetektKotlinCompilerPlugin")) {
      expect("refused without a setting: " + cls, !matches(known, cls));
    }

    expect(
        "the error for an unknown plugin names ignored_gradle_plugins",
        script.contains("applies the Gradle plugin ${cls}, which the rules cannot stand in for; if it leaves the app as it is (it only tests, checks or uploads), list it in `ignored_gradle_plugins` of the pin target"));
    expect("the pin reads -Prdf.ignored_plugins", script.contains("prop('rdf.ignored_plugins')"));
    expect("the pin records the ignored classes", script.contains("pj.ignored_gradle_plugins = ignored"));

    if (failures > 0) {
      System.err.println(failures + " failure(s)");
      System.exit(1);
    }
    System.out.println("PASS");
  }
}
