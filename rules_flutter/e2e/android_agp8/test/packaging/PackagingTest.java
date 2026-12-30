import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Paths;
import java.util.TreeMap;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** The debug APK against what stock Gradle makes of the same project (`flutter build apk --debug`, 3.47.7). */
public final class PackagingTest {
  public static void main(String[] args) throws Exception {
    // `androidResources.noCompress`: `model` from the `android` block, which is an ending and no extension, and
    // `weights` from `androidComponents`.
    TreeMap<String, Boolean> stored = new TreeMap<>();
    stored.put("assets/flutter_assets/assets/dart.model", true);
    stored.put("assets/flutter_assets/assets/dart.plain", false);
    stored.put("assets/native.model", true);
    stored.put("assets/native.plain", false);
    stored.put("assets/native.supermodel", true);
    stored.put("assets/native.weights", true);
    stored.put("res/raw/raw_model.model", true);
    stored.put("res/raw/raw_plain.plain", false);
    // Files of a jar: the same endings and those Gradle never compresses, whatever they are in the jar.
    for (String how : new String[] {"deflated", "stored"}) {
      for (String ending : new String[] {"png", "supermodel", "tflite", "webp", "weights"}) {
        stored.put("pictures/" + how + "." + ending, true);
      }
      stored.put("pictures/" + how + ".plain", false);
    }
    // `packaging.jniLibs.keepDebugSymbols` names the arm64 library alone; the others are stripped.
    TreeMap<String, Boolean> symbols = new TreeMap<>();
    symbols.put("lib/arm64-v8a/libflutter.so", true);
    symbols.put("lib/armeabi-v7a/libflutter.so", false);
    symbols.put("lib/x86_64/libflutter.so", false);

    TreeMap<String, Boolean> storedHere = new TreeMap<>();
    TreeMap<String, Boolean> symbolsHere = new TreeMap<>();
    try (ZipFile apk = new ZipFile(Paths.get(args[0]).toFile())) {
      for (String name : stored.keySet()) {
        ZipEntry e = apk.getEntry(name);
        storedHere.put(name, e == null ? null : e.getMethod() == ZipEntry.STORED);
      }
      for (String name : symbols.keySet()) {
        symbolsHere.put(name, hasSymbolTable(apk, name));
      }
    }
    same("stored in the APK", stored, storedHere);
    same("has debug symbols", symbols, symbolsHere);
  }

  /** Whether the ELF file has a `.symtab`, the section stripping takes away. */
  private static boolean hasSymbolTable(ZipFile apk, String name) throws IOException {
    try (InputStream so = apk.getInputStream(apk.getEntry(name))) {
      ByteBuffer header = ByteBuffer.wrap(so.readNBytes(64)).order(ByteOrder.LITTLE_ENDIAN);
      boolean wide = header.get(4) == 2;
      long sections = wide ? header.getLong(0x28) : header.getInt(0x20);
      int size = header.getShort(wide ? 0x3a : 0x2e);
      int count = header.getShort(wide ? 0x3c : 0x30);
      so.skipNBytes(sections - 64);
      ByteBuffer table = ByteBuffer.wrap(so.readNBytes(size * count)).order(ByteOrder.LITTLE_ENDIAN);
      for (int i = 0; i < count; i++) if (table.getInt(i * size + 4) == 2) return true;
      return false;
    }
  }

  private static void same(String what, Object expected, Object actual) {
    if (!expected.equals(actual)) throw new AssertionError(what + ":\n  stock " + expected + "\n  here  " + actual);
  }
}
