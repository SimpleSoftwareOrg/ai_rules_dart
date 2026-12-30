// The Gradle plugins the pin accepts without a setting (`rdfKnownPlugins` of model.init.gradle), and
// the pin's error for any other plugin; likewise the Gradle task classes the rules stand in for
// (`rdfReplayedTaskClasses`) and the error for any other task a variant's build waits for. Checked on
// every host. gradle_plugins_doc_test.sh (a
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
    return list(script, "rdfKnownPlugins");
  }

  /** The quoted entries of `ext.<name> = [ ... ]`, comments left out. */
  static TreeSet<String> list(String script, String name) {
    int start = script.indexOf("ext." + name + " = [");
    int end = script.indexOf("\n]\n", start);
    if (start < 0 || end < 0) throw new IllegalStateException("model.init.gradle has no `ext." + name + " = [ ... ]`");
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
        "org.jetbrains.kotlinx.serialization.gradle.SerializationGradleSubplugin",
        "org.jetbrains.kotlin.gradle.internal.ParcelizeSubplugin",
        "de.mannodermaus.gradle.plugins.junit5.AndroidJUnitPlatformPlugin",
        "org.jlleitschuh.gradle.ktlint.KtlintPlugin",
        "org.jlleitschuh.gradle.ktlint.KtlintBasePlugin",
        "kotlinx.kover.gradle.plugin.KoverGradlePlugin",
        "io.gitlab.arturbosch.detekt.DetektPlugin",
        "dev.detekt.gradle.plugin.DetektBasePlugin",
        "com.diffplug.gradle.spotless.SpotlessPlugin",
        "org.jetbrains.dokka.gradle.DokkaPlugin",
        "com.github.benmanes.gradle.versions.VersionsPlugin",
        "com.github.triplet.gradle.play.PlayPublisherPlugin",
        "com.google.firebase.crashlytics.buildtools.gradle.CrashlyticsPlugin",
        "com.google.firebase.perf.plugin.FirebasePerfPlugin")) {
      expect("accepted without a setting: " + cls, matches(known, cls));
    }
    for (String cls : List.of(
        "io.sentry.android.gradle.SentryPlugin",
        "com.google.android.gms.oss.licenses.plugin.OssLicensesPlugin",
        "io.github.detekt.gradle.DetektKotlinCompilerPlugin",
        "org.jetbrains.kotlin.gradle.internal.AndroidExtensionsSubpluginIndicator",
        "org.jetbrains.kotlin.gradle.internal.AndroidExtensionsSubplugin")) {
      expect("refused without a setting: " + cls, !matches(known, cls));
    }

    expect(
        "legacy kotlin-android-extensions is refused with a migration hint to parcelize",
        script.contains("applies the deprecated kotlin-android-extensions Gradle plugin")
            && script.contains("org.jetbrains.kotlin.plugin.parcelize"));

    expect(
        "the error for an unknown plugin names ignored_gradle_plugins",
        script.contains("applies the Gradle plugin ${cls}, which the rules cannot stand in for; if it leaves the app as it is (it only tests, checks or uploads), list it in `ignored_gradle_plugins` of the pin target"));
    expect("the pin reads -Prdf.ignored_plugins", script.contains("prop('rdf.ignored_plugins')"));
    expect("the pin records the ignored classes", script.contains("pj.ignored_gradle_plugins = ignored"));
    expect("the pin reads Firebase Performance state", script.contains("def rdfFirebasePerf(Object p, Object v, Object a)"));
    expect("the pin checks firebasePerformanceInstrumentationEnabled", script.contains("firebasePerformanceInstrumentationEnabled"));
    expect("the pin records vj.firebase_perf", script.contains("vj.firebase_perf = firebasePerf"));
    expect("the pin records Firebase Performance ignored flag", script.contains("if (perfIgnored) firebasePerf.ignored = true"));

    // Tasks: classes seen in the task graphs of real pins (AGP 8 and 9, Flutter 3.47) are replayed;
    // a task class of Gradle itself, of buildSrc or of another plugin is not.
    TreeSet<String> replayed = list(script, "rdfReplayedTaskClasses");
    for (String cls : List.of(
        "com.android.build.gradle.tasks.MergeSourceSetFolders",
        "com.android.build.gradle.internal.tasks.ValidateResourcesTask",
        "com.android.build.gradle.tasks.GenerateResValues",
        "com.flutter.gradle.tasks.FlutterTask",
        "com.flutter.gradle.tasks.CopyFlutterJniLibsTask",
        "org.jetbrains.kotlin.gradle.tasks.KotlinCompile",
        "org.jetbrains.kotlin.gradle.internal.KaptGenerateStubsTask",
        "com.google.devtools.ksp.gradle.KspAATask",
        "com.google.gms.googleservices.GoogleServicesTask",
        "com.google.firebase.crashlytics.buildtools.gradle.tasks.InjectMappingFileIdTask",
        "com.google.firebase.crashlytics.buildtools.gradle.tasks.InjectVersionControlInfoTask")) {
      expect("task class replayed: " + cls, matches(replayed, cls));
    }
    for (String cls : List.of(
        "org.gradle.api.tasks.Exec",
        "org.gradle.api.tasks.Copy",
        "org.gradle.api.tasks.Sync",
        "org.gradle.api.DefaultTask",
        "de.undercouch.gradle.tasks.download.Download",
        "SetupNativeTask")) {
      expect("task class not replayed: " + cls, !matches(replayed, cls));
    }
    expect("a DefaultTask without actions is a lifecycle task",
        script.contains("cls == 'org.gradle.api.DefaultTask' && t.actions.isEmpty()"));
    for (String root : List.of("'preBuild'", "\"pre${V}Build\"", "\"merge${V}JniLibFolders\"", "\"merge${V}Assets\"",
        "\"generate${V}Sources\"", "\"generate${V}Resources\"")) {
      expect("the walk starts at " + root, script.contains(root));
    }
    expect("the error names the task and its class",
        script.contains("the Gradle task ${t.path} (${cls}) ${f.why} ${vns}, and the pin does not run it: its output is not part of the model"));
    expect("a task of another class runs when Gradle builds", script.contains("why = \"runs when Gradle builds\""));
    // Flutter's own asset copy is a plain Copy before Flutter 3.50: accepted by its name in a project
    // whose `flutter` extension is Flutter's (a kapt or KSP app reaches it through process<V>Resources).
    expect("Flutter's copyFlutterAssets<Variant> is accepted", script.contains("t.name ==~ /copyFlutterAssets[A-Z].*/"));
    expect("the walk does not go on through a replayed task", script.contains("if (replayed && !lifecycle && !roots.contains(t)) continue"));
    // A doFirst/doLast of a build file, closure or Action, is named so by Gradle; AGP's own actions
    // are `Execute taskAction`.
    expect("a doFirst/doLast action is caught on a replayed task",
        script.contains("==~ /Execute do(First|Last) \\{\\} action/") && script.contains("has a doFirst/doLast action of a build file"));
    // Not silently passed: a task whose dependencies Gradle cannot resolve (a missing SDK package)
    // fails the pin, naming the task and Gradle's error.
    expect("unreadable dependencies fail the pin",
        script.contains("Gradle cannot say what the task ${t.path} (${cls}) waits for when it builds ${vns}, so the pin cannot check those tasks: ${f.unreadable}")
            && !script.contains("rdfTry({ t.taskDependencies.getDependencies(t) })"));
    expect("the error for a plugin project names gradle_fallback and ignored_gradle_tasks",
        script.contains("list ${p.path} in `gradle_fallback` of the pin target, so Gradle builds it and runs the task, or, if the task changes nothing the app is built from (a lint or report task), list `${t.name}` in `ignored_gradle_tasks`"));
    expect("the error for the app names ignored_gradle_tasks",
        script.contains("then list `${t.name}` in `ignored_gradle_tasks` of the pin target"));
    expect("the pin reads -Prdf.ignored_tasks", script.contains("prop('rdf.ignored_tasks')"));
    expect("an entry matches a task by name or path", script.contains("it == t.name || it == t.path"));
    expect("the pin records the ignored tasks", script.contains("pj.ignored_gradle_tasks = ignoredT as List"));
    expect("the pin prints an unused entry", script.contains("rdf: ignored_gradle_tasks: ${it} matches no task"));

    // Multi-output splits are refused during pinning; unsupported app DSL settings are recorded so targets.bzl warns.
    expect("splits producing several outputs fail during pinning", script.contains("several outputs (APK splits by ABI or density)"));
    for (String recorded : List.of(
        "pj.dynamic_feature_plugin = true",
        "pj.dynamic_features = df",
        "pj.asset_packs = ap",
        "pj.generate_locale_config = true",
        "pj.no_compress = nc",
        "vj.no_compress = vnc",
        "vj.ignored_assets = ia",
        "vj.aapt_parameters = aaptParameters",
        "vj.locale_filters = lf",
        "pk.jni_keep_debug_symbols = kds")) {
      expect("the pin records " + recorded, script.contains(recorded));
    }

    if (failures > 0) {
      System.err.println(failures + " failure(s)");
      System.exit(1);
    }
    System.out.println("PASS");
  }
}
