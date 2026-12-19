// Which entries of a zip part are stored rather than deflated. Kept apart from Apk.java, which needs
// AGP's signer, so that a test checks it on any host.
package rules_flutter.android;

import java.util.List;
import java.util.Locale;
import java.util.Set;

final class NoCompress {
  private NoCompress() {}

  // Extensions the Android packager never compresses (aapt's list), used for assets.
  static final Set<String> EXTENSIONS = Set.of(
      "jpg", "jpeg", "png", "gif", "opus", "wav", "mp2", "mp3", "ogg", "aac", "mpg", "mpeg", "mid", "midi", "smf", "jet",
      "rtttl", "imy", "xmf", "mp4", "m4a", "m4v", "3gp", "3gpp", "3g2", "3gpp2", "amr", "awb", "wma", "wmv", "webm", "mkv", "tflite");

  // The kernel of a debug build, `flutter_assets/kernel_blob.bin`: the whole program, hundreds of
  // megabytes in a large app. AGP deflates it like any asset (its list has no `bin`), but it is only
  // in a debug build, which is made to be installed and run at once: storing it costs no compression
  // when the APK is made and lets the engine map it rather than inflate it. Only this name: a `.bin`
  // asset of the app's own is compressed as AGP compresses it.
  static final String KERNEL = "kernel_blob.bin";

  /** Whether an empty string in `noCompress` tells the packager not to compress anything. */
  static boolean storesAll(List<String> extra) {
    if (extra == null) return false;
    for (String p : extra) {
      if (p != null && p.isEmpty()) return true;
    }
    return false;
  }

  /** Whether the entry `name` (`assets/flutter_assets/kernel_blob.bin`) is stored. */
  static boolean stored(String name) {
    return stored(name, List.of());
  }

  /** Whether the entry `name` is stored under the built-in list or the app's `noCompress`. */
  static boolean stored(String name, List<String> extra) {
    int slash = name.lastIndexOf('/');
    String base = name.substring(slash + 1);
    if (base.equals(KERNEL)) return true;
    int dot = base.lastIndexOf('.');
    if (dot >= 0 && EXTENSIONS.contains(base.substring(dot + 1).toLowerCase(Locale.ROOT))) return true;
    if (extra == null || extra.isEmpty()) return false;
    String lowerName = name.toLowerCase(Locale.ROOT);
    String lowerBase = base.toLowerCase(Locale.ROOT);
    for (String raw : extra) {
      if (raw == null) continue;
      if (raw.isEmpty()) return true;
      String pat = raw.toLowerCase(Locale.ROOT);
      if (pat.indexOf('/') >= 0) {
        String rel = pat.startsWith("/") ? pat.substring(1) : pat;
        if (lowerName.equals(rel) || lowerName.endsWith("/" + rel)) return true;
      } else if (pat.startsWith(".")) {
        if (lowerBase.endsWith(pat)) return true;
      } else if (lowerBase.endsWith("." + pat) || lowerBase.equals(pat)) {
        return true;
      }
    }
    return false;
  }
}
