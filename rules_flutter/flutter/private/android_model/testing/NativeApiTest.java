// The API level of a native library from its `.note.android.ident` (see NativeApi.java), checked on
// any host against small ELF files written here: 64- and 32-bit, the note after another one, an
// 8-aligned note segment, and files that have no such note or are not ELF at all.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

public final class NativeApiTest {
  private static int failures = 0;

  private static void expect(String what, Object got, Object want) {
    if (!java.util.Objects.equals(got, want)) {
      System.err.println("FAIL: " + what + ": got " + got + ", want " + want);
      failures++;
    }
  }

  /** One ELF note: name, padded; desc, padded. */
  private static byte[] note(String name, int type, byte[] desc, int align) {
    byte[] n = (name + "\0").getBytes(StandardCharsets.US_ASCII);
    ByteBuffer b = ByteBuffer.allocate(12 + pad(n.length, align) + pad(desc.length, align)).order(ByteOrder.LITTLE_ENDIAN);
    b.putInt(n.length).putInt(desc.length).putInt(type);
    b.put(n).position(12 + pad(n.length, align));
    b.put(desc);
    return b.array();
  }

  private static int pad(int n, int align) {
    return (n + align - 1) / align * align;
  }

  /** The desc of the NDK's note: the API level, then the NDK's version and build number. */
  private static byte[] androidDesc(int api) {
    ByteBuffer b = ByteBuffer.allocate(84).order(ByteOrder.LITTLE_ENDIAN);
    b.putInt(api);
    b.put("r28c".getBytes(StandardCharsets.US_ASCII));
    return b.array();
  }

  /** An ELF library with one PT_LOAD and one PT_NOTE whose content is `notes`. */
  private static byte[] elf(boolean is64, byte[] notes, int noteAlign) {
    int ehsize = is64 ? 64 : 52;
    int phentsize = is64 ? 56 : 32;
    int notesAt = ehsize + 2 * phentsize;
    ByteBuffer b = ByteBuffer.allocate(notesAt + notes.length).order(ByteOrder.LITTLE_ENDIAN);
    b.put(new byte[] {0x7f, 'E', 'L', 'F', (byte) (is64 ? 2 : 1), 1, 1, 0});
    b.putShort(16, (short) 3); // ET_DYN
    b.putShort(18, (short) (is64 ? 183 : 40)); // arm64, arm
    if (is64) {
      b.putLong(0x20, ehsize);
      b.putShort(0x36, (short) phentsize);
      b.putShort(0x38, (short) 2);
    } else {
      b.putInt(0x1c, ehsize);
      b.putShort(0x2a, (short) phentsize);
      b.putShort(0x2c, (short) 2);
    }
    int load = ehsize;
    int ph = ehsize + phentsize;
    b.putInt(load, 1); // PT_LOAD
    b.putInt(ph, 4); // PT_NOTE
    if (is64) {
      b.putLong(ph + 8, notesAt);
      b.putLong(ph + 32, notes.length);
      b.putLong(ph + 48, noteAlign);
    } else {
      b.putInt(ph + 4, notesAt);
      b.putInt(ph + 16, notes.length);
      b.putInt(ph + 28, noteAlign);
    }
    b.position(notesAt);
    b.put(notes);
    return b.array();
  }

  private static byte[] concat(byte[]... parts) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (byte[] p : parts) out.writeBytes(p);
    return out.toByteArray();
  }

  private static int api(byte[] elf) {
    return NativeApi.of(ByteBuffer.wrap(elf));
  }

  public static void main(String[] args) throws Exception {
    byte[] buildId = note("GNU", 3, new byte[] {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}, 4);
    expect("ELF64 with the NDK's note", api(elf(true, note("Android", 1, androidDesc(31), 4), 4)), 31);
    expect("ELF64, the note after a build id", api(elf(true, concat(buildId, note("Android", 1, androidDesc(24), 4)), 4)), 24);
    expect("ELF32 with the NDK's note", api(elf(false, note("Android", 1, androidDesc(21), 4), 4)), 21);
    expect("ELF64, an 8-aligned note segment", api(elf(true, concat(note("GNU", 5, new byte[12], 8), note("Android", 1, androidDesc(29), 8)), 8)), 29);
    expect("a library of another toolchain (no Android note)", api(elf(true, buildId, 4)), -1);
    expect("a note named Android of another type", api(elf(true, note("Android", 2, androidDesc(31), 4), 4)), -1);
    byte[] full = elf(true, note("Android", 1, androidDesc(31), 4), 4);
    expect("a truncated library", api(java.util.Arrays.copyOf(full, full.length - 90)), -1);
    expect("not ELF", api("not an ELF file at all, but long enough to have a header".getBytes(StandardCharsets.US_ASCII)), -1);
    expect("empty", api(new byte[0]), -1);
    byte[] badPh = full.clone();
    ByteBuffer.wrap(badPh).order(ByteOrder.LITTLE_ENDIAN).putLong(0x20, 1L << 40);
    expect("program headers past the end", api(badPh), -1);

    Path dir = Files.createTempDirectory("native_api");
    Path lib = dir.resolve("libdartjni.so");
    Files.write(lib, full);
    expect("a file", NativeApi.of(lib), 31);
    java.util.List<String> none = java.util.List.of();
    expect("no check without a minSdk", NativeApi.check("lib/arm64-v8a/libdartjni.so", lib, 0, none), null);
    expect("API at the minSdk", NativeApi.check("lib/arm64-v8a/libdartjni.so", lib, 31, none), null);
    expect("API below the minSdk", NativeApi.check("lib/arm64-v8a/libdartjni.so", lib, 33, none), null);
    expect("a library the app lists in native_above_min_sdk",
        NativeApi.check("lib/arm64-v8a/libdartjni.so", lib, 24, java.util.List.of("libdartjni.so")), null);
    String problem = NativeApi.check("lib/arm64-v8a/libdartjni.so (bazel-out/x/libdartjni.so)", lib, 24, java.util.List.of("libother.so"));
    for (String part : new String[] {
      "lib/arm64-v8a/libdartjni.so (bazel-out/x/libdartjni.so) is built for Android API 31, above the app's minSdk 24",
      "built by Bazel with the NDK's C toolchains",
      "in MODULE.bazel, `android_ndk_repository_extension.configure(api_level = 24)`",
      "built by a package's build hook: the build flag `--@rules_dart//dart:hook_android_api=24`",
      "in .bazelrc as `build --@rules_dart//dart:hook_android_api=24` (not in MODULE.bazel)",
      "prebuilt (a vendored .so, or one a hook downloads): a build of it for API 24 or lower from its publisher, or a minSdk of 31 or higher",
      "`native_above_min_sdk = [\"libdartjni.so\"]` of `flutter_android_app`",
    }) {
      if (problem == null || !problem.contains(part)) {
        System.err.println("FAIL: the message should say " + part + ", got " + problem);
        failures++;
      }
    }
    Path other = dir.resolve("libother.so");
    Files.write(other, elf(true, buildId, 4));
    expect("a library without the note is not checked", NativeApi.check("lib/arm64-v8a/libother.so", other, 24, none), null);

    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
