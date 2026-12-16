// The Crashlytics mapping file id of a release (see Crashlytics.java), checked on any host: a hash of the
// mapping file, written over the placeholder in a resource archive without moving a byte of anything else.
package rules_flutter.android;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

public final class CrashlyticsTest {
  private static int failures = 0;

  private static void expect(String name, boolean ok) {
    if (!ok) {
      System.err.println("FAIL: " + name);
      failures++;
    }
  }

  private static byte[] table(String text, java.nio.charset.Charset cs) {
    return ("\u0001\u0002pool " + text + " end").getBytes(cs);
  }

  private static void zip(Path out, String table, byte[] tableBytes) throws Exception {
    try (ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(out))) {
      ZipEntry m = new ZipEntry("AndroidManifest.xml");
      zos.putNextEntry(m);
      zos.write("manifest".getBytes(StandardCharsets.UTF_8));
      zos.closeEntry();
      ZipEntry t = new ZipEntry(table);
      t.setMethod(ZipEntry.STORED);
      CRC32 crc = new CRC32();
      crc.update(tableBytes);
      t.setSize(tableBytes.length);
      t.setCompressedSize(tableBytes.length);
      t.setCrc(crc.getValue());
      zos.putNextEntry(t);
      zos.write(tableBytes);
      zos.closeEntry();
    }
  }

  private static byte[] entry(Path zip, String name) throws Exception {
    try (ZipFile zf = new ZipFile(zip.toFile())) {
      ZipEntry e = zf.getEntry(name);
      return e == null ? null : zf.getInputStream(e).readAllBytes();
    }
  }

  public static void main(String[] args) throws Exception {
    byte[] mapping = "# compiler: R8\na.B -> c:\n".getBytes(StandardCharsets.UTF_8);
    String id = Crashlytics.mappingFileId("dev.rdf.app", mapping);
    expect("32 hex digits: " + id, id.matches("[0-9a-f]{32}"));
    expect("the same mapping gives the same id", id.equals(Crashlytics.mappingFileId("dev.rdf.app", mapping.clone())));
    expect("another mapping gives another id", !id.equals(Crashlytics.mappingFileId("dev.rdf.app", "# compiler: R8\na.B -> d:\n".getBytes(StandardCharsets.UTF_8))));
    expect("another application id gives another id", !id.equals(Crashlytics.mappingFileId("dev.rdf.other", mapping)));
    expect("the placeholder is as long as an id and not hexadecimal", Crashlytics.PLACEHOLDER.length() == 32 && !Crashlytics.PLACEHOLDER.matches("[0-9a-f]{32}"));

    // The table: the id over the placeholder, in either encoding of a string pool, nothing else moved.
    for (java.nio.charset.Charset cs : List.of(StandardCharsets.UTF_8, StandardCharsets.UTF_16LE)) {
      byte[] patched = Crashlytics.patchTable(table(Crashlytics.PLACEHOLDER, cs), id, "t");
      expect("patched in " + cs, java.util.Arrays.equals(patched, table(id, cs)));
    }
    try {
      Crashlytics.patchTable(table("no placeholder", StandardCharsets.UTF_8), id, "t");
      expect("a table without the placeholder fails", false);
    } catch (IllegalStateException e) {
      expect("the failure counts the placeholders: " + e.getMessage(), e.getMessage().contains("0 times"));
    }
    try {
      Crashlytics.patchTable(table(Crashlytics.PLACEHOLDER + Crashlytics.PLACEHOLDER, StandardCharsets.UTF_8), id, "t");
      expect("a table with the placeholder twice fails", false);
    } catch (IllegalStateException e) {
      expect("the failure counts the placeholders: " + e.getMessage(), e.getMessage().contains("2 times"));
    }

    // The command: the values file and the archives (an APK's `resources.arsc`, a bundle's `resources.pb`).
    Path dir = Files.createTempDirectory("crashlytics_test");
    Path map = Files.write(dir.resolve("mapping.txt"), mapping);
    Path apk = dir.resolve("res.ap_");
    Path proto = dir.resolve("proto.ap_");
    zip(apk, "resources.arsc", table(Crashlytics.PLACEHOLDER, StandardCharsets.UTF_8));
    zip(proto, "resources.pb", table(Crashlytics.PLACEHOLDER, StandardCharsets.UTF_8));
    Path values = dir.resolve("res/values/com_google_firebase_crashlytics_mappingfileid.xml");
    Path apkOut = dir.resolve("out.ap_");
    Path protoOut = dir.resolve("proto_out.ap_");
    int rc = Crashlytics.id(List.of("--application-id", "dev.rdf.app", "--mapping", map.toString(), "--out", values.toString(),
        "--patch-in", apk.toString(), "--patch-out", apkOut.toString(), "--patch-in", proto.toString(), "--patch-out", protoOut.toString()), System.err);
    expect("the command succeeds", rc == 0);
    String xml = Files.readString(values);
    expect(
        "the values file has the id as a string that is not translatable: " + xml,
        xml.contains("<string name=\"com.google.firebase.crashlytics.mapping_file_id\" tools:ignore=\"UnusedResources,TypographyDashes\" translatable=\"false\">" + id + "</string>"));
    expect("the APK's table has the id", java.util.Arrays.equals(entry(apkOut, "resources.arsc"), table(id, StandardCharsets.UTF_8)));
    expect("the bundle's table has the id", java.util.Arrays.equals(entry(protoOut, "resources.pb"), table(id, StandardCharsets.UTF_8)));
    expect("the other entries are kept", "manifest".equals(new String(entry(apkOut, "AndroidManifest.xml"), StandardCharsets.UTF_8)));
    try (ZipFile zf = new ZipFile(apkOut.toFile())) {
      expect("a stored table stays stored", zf.getEntry("resources.arsc").getMethod() == ZipEntry.STORED);
    }

    if (failures > 0) {
      System.err.println(failures + " failed");
      System.exit(1);
    }
    System.out.println("crashlytics_test: all passed");
  }
}
