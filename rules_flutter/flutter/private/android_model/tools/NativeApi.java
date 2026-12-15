// The Android API level a native library was built for, from its `.note.android.ident` (the note the
// NDK's crtbegin puts in every library it links). Kept apart from Apk.java, which needs AGP's signer,
// so that a test checks it on any host.
package rules_flutter.android;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.nio.file.Path;

final class NativeApi {
  private NativeApi() {}

  private static final int PT_NOTE = 4;
  private static final int NT_ANDROID_TYPE_IDENT = 1;

  /**
   * The API level in the Android note of an ELF library, or -1 when it has none: not a little-endian
   * ELF file, or not linked by the NDK (a library of another toolchain), or malformed.
   */
  static int of(ByteBuffer elf) {
    try {
      ByteBuffer b = elf.duplicate().order(ByteOrder.LITTLE_ENDIAN);
      if (b.limit() < 52 || b.get(0) != 0x7f || b.get(1) != 'E' || b.get(2) != 'L' || b.get(3) != 'F') return -1;
      boolean is64 = b.get(4) == 2;
      if (!is64 && b.get(4) != 1) return -1;
      if (b.get(5) != 1) return -1;
      long phoff = is64 ? b.getLong(0x20) : Integer.toUnsignedLong(b.getInt(0x1c));
      int phentsize = Short.toUnsignedInt(b.getShort(is64 ? 0x36 : 0x2a));
      int phnum = Short.toUnsignedInt(b.getShort(is64 ? 0x38 : 0x2c));
      for (int i = 0; i < phnum; i++) {
        long ph = phoff + (long) i * phentsize;
        if (ph < 0 || ph + (is64 ? 56 : 32) > b.limit()) return -1;
        int p = (int) ph;
        if (b.getInt(p) != PT_NOTE) continue;
        long offset = is64 ? b.getLong(p + 8) : Integer.toUnsignedLong(b.getInt(p + 4));
        long size = is64 ? b.getLong(p + 32) : Integer.toUnsignedLong(b.getInt(p + 16));
        long align = is64 ? b.getLong(p + 48) : Integer.toUnsignedLong(b.getInt(p + 28));
        int api = inNotes(b, offset, size, align == 8 ? 8 : 4);
        if (api >= 0) return api;
      }
      return -1;
    } catch (IndexOutOfBoundsException e) {
      return -1;
    }
  }

  /** The API level of the Android note among the notes at `offset`, or -1. */
  private static int inNotes(ByteBuffer b, long offset, long size, int align) {
    if (offset < 0 || size < 0 || offset + size > b.limit()) return -1;
    int at = (int) offset;
    int end = (int) (offset + size);
    while (at + 12 <= end) {
      int namesz = b.getInt(at);
      int descsz = b.getInt(at + 4);
      int type = b.getInt(at + 8);
      if (namesz < 0 || descsz < 0) return -1;
      int name = at + 12;
      int desc = name + pad(namesz, align);
      if (desc + descsz > end || desc < name) return -1;
      if (type == NT_ANDROID_TYPE_IDENT && namesz == 8 && descsz >= 4 && isAndroid(b, name)) return b.getInt(desc);
      at = desc + pad(descsz, align);
    }
    return -1;
  }

  private static int pad(int n, int align) {
    return (n + align - 1) & -align;
  }

  private static boolean isAndroid(ByteBuffer b, int at) {
    byte[] want = {'A', 'n', 'd', 'r', 'o', 'i', 'd', 0};
    for (int i = 0; i < want.length; i++) {
      if (b.get(at + i) != want[i]) return false;
    }
    return true;
  }

  /** The API level of the library `file` (see {@link #of(ByteBuffer)}). */
  static int of(Path file) throws IOException {
    return of(ByteBuffer.wrap(Files.readAllBytes(file)));
  }

  /**
   * What is wrong with packaging `name` (file name `base`), built for API `api`, in an app of
   * `minSdk`; null when nothing is. A library built for a higher API than the app's minSdk is not
   * guaranteed to load on the older devices the app installs on: one with ELF TLS (API 29 and up) fails `dlopen` on Android 9 and
   * older, and the app loses the plugin at start without any sign at build time. The message names
   * the fix for each way the library can come into the app.
   */
  static String problem(String name, String base, int api, int minSdk) {
    if (api < 0 || minSdk <= 0 || api <= minSdk) return null;
    return name + " is built for Android API " + api + ", above the app's minSdk " + minSdk
        + ": on a device below API " + api + " it may fail to load (one with ELF TLS fails `dlopen` on Android 9 and older)."
        + " The fix depends on where the library comes from:\n"
        + "  - built by Bazel with the NDK's C toolchains (a cc_shared_library, package:jni, a plugin's native_deps):"
        + " in MODULE.bazel, `android_ndk_repository_extension.configure(api_level = " + minSdk + ")`"
        + " (rules_android_ndk targets API 31 by default);\n"
        + "  - built by a package's build hook: the build flag `--@rules_dart//dart:hook_android_api=" + minSdk + "`,"
        + " in .bazelrc as `build --@rules_dart//dart:hook_android_api=" + minSdk + "` (not in MODULE.bazel);\n"
        + "  - prebuilt (a vendored .so, or one a hook downloads): a build of it for API " + minSdk + " or lower from its"
        + " publisher, or a minSdk of " + api + " or higher; if it is known to load on the older devices,"
        + " `native_above_min_sdk = [\"" + base + "\"]` of `flutter_android_app` packages it as it is.";
  }

  /**
   * {@link #problem} of the library `file`, packaged as `name`; null as well when the app lists its
   * file name in `allowed` (`native_above_min_sdk` of `flutter_android_app`).
   */
  static String check(String name, Path file, int minSdk, java.util.Collection<String> allowed) throws IOException {
    String base = file.getFileName().toString();
    if (minSdk <= 0 || allowed.contains(base)) return null;
    return problem(name, base, of(file), minSdk);
  }
}
