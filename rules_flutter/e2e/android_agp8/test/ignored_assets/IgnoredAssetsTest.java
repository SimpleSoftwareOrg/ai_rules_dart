import java.util.Collection;
import java.util.List;
import java.util.SortedSet;
import java.util.TreeSet;
import java.util.zip.ZipFile;

/**
 * The assets of the debug APK and bundle, then of the release ones. What is expected here is what
 * `flutter build` (Gradle) puts into them from the same project.
 */
public final class IgnoredAssetsTest {
  // `.DS_Store`, `.env`, `notes.txt~` and `_drafts/a.txt` are in the app and in its library `notes`;
  // `scanner/sizes.txt` is from `scanner.aar`.
  private static final List<String> DEBUG =
      List.of("native.model", "native.plain", "native.supermodel", "native.weights", "notes/kept.txt", "scanner/sizes.txt");
  // The app's own patterns let two of them in. The library's files met the default patterns before.
  private static final List<String> RELEASE =
      List.of(".env", "_drafts/a.txt", "native.model", "native.plain", "native.supermodel", "notes/kept.txt", "scanner/sizes.txt");
  // Flutter's assets are never filtered: apps read a `.env` of the pubspec at run time.
  private static final List<String> FLUTTER = List.of(".env", "_x/a.txt");

  public static void main(String[] args) throws Exception {
    boolean failed = false;
    for (int i = 0; i < args.length; i++) {
      SortedSet<String> android = new TreeSet<>();
      SortedSet<String> flutter = new TreeSet<>();
      try (ZipFile zip = new ZipFile(args[i])) {
        zip.stream().map(entry -> entry.getName().replaceFirst("^base/", "")).forEach(name -> {
          if (name.startsWith("assets/flutter_assets/")) {
            flutter.add(name.substring("assets/flutter_assets/".length()));
          } else if (name.startsWith("assets/") && !name.startsWith("assets/dexopt/")) {
            android.add(name.substring("assets/".length()));
          }
        });
      }
      Collection<String> stock = new TreeSet<>(i < 2 ? DEBUG : RELEASE);
      if (!android.equals(stock)) {
        System.err.println(args[i] + "\n  stock " + stock + "\n  here  " + android);
        failed = true;
      }
      if (!flutter.containsAll(FLUTTER)) {
        System.err.println(args[i] + " lacks one of Flutter's assets " + FLUTTER + ": " + flutter);
        failed = true;
      }
    }
    if (failed) System.exit(1);
  }
}
