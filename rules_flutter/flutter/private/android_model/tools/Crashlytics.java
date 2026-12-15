// The Firebase Crashlytics mapping file id of a release: the string resource
// `com.google.firebase.crashlytics.mapping_file_id`, which names the mapping file R8 wrote. The
// Crashlytics Gradle plugin writes a random id before R8 runs; here the id is a hash of the mapping file
// itself, so it changes exactly when the mapping does. The resources R8 reads carry a placeholder of the
// same length (the id cannot be an input of the R8 run it names); after R8, `crashlyticspatch` writes the
// id over the placeholder in the resource table of each resource archive (`resources.arsc`, or
// `resources.pb` in the proto format of a bundle). Pure JDK.
package rules_flutter.android;

import java.io.InputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HexFormat;
import java.util.List;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

final class Crashlytics {
  private Crashlytics() {}

  /**
   * What the resources of a release carry until R8 has run: 32 characters, as long as an id, and not
   * hexadecimal, so that an APK that was not patched fails its check (see `_CRASHLYTICS_PLACEHOLDER` of
   * targets.bzl).
   */
  static final String PLACEHOLDER = "RDF-CRASHLYTICS-MAPPING-FILE-ID!";

  /** The values file, as the Crashlytics Gradle plugin writes it (see `_crashlytics_values` of targets.bzl). */
  static String values(String mappingFileId) {
    return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        + "<resources xmlns:tools=\"http://schemas.android.com/tools\">\n"
        + "<string name=\"com.google.firebase.crashlytics.mapping_file_id\" tools:ignore=\"UnusedResources,TypographyDashes\" translatable=\"false\">"
        + mappingFileId
        + "</string>\n"
        + "</resources>\n";
  }

  /**
   * 32 hex digits, the form of the plugin's ids: the first 16 bytes of a SHA-256 over the application id
   * and the mapping file.
   */
  static String mappingFileId(String applicationId, byte[] mapping) throws Exception {
    MessageDigest md = MessageDigest.getInstance("SHA-256");
    field(md, applicationId.getBytes(StandardCharsets.UTF_8));
    field(md, mapping);
    return HexFormat.of().formatHex(md.digest(), 0, 16);
  }

  /** One field of the hash: its length first, so that two fields never read as one. */
  private static void field(MessageDigest md, byte[] bytes) {
    long n = bytes.length;
    for (int i = 7; i >= 0; i--) md.update((byte) (n >>> (8 * i)));
    md.update(bytes);
  }

  /** Where `needle` starts in `hay`, every time. */
  private static List<Integer> find(byte[] hay, byte[] needle) {
    List<Integer> at = new ArrayList<>();
    outer:
    for (int i = 0; i + needle.length <= hay.length; i++) {
      for (int j = 0; j < needle.length; j++) if (hay[i + j] != needle[j]) continue outer;
      at.add(i);
    }
    return at;
  }

  /**
   * The resource table with the id written over the placeholder: the same length in the same encoding
   * (a string pool of UTF-8 or UTF-16, a protobuf string), so that no length or offset changes. The
   * placeholder must be there exactly once.
   */
  static byte[] patchTable(byte[] table, String id, String entry) {
    if (id.length() != PLACEHOLDER.length()) throw new IllegalArgumentException("the id " + id + " is not " + PLACEHOLDER.length() + " characters");
    byte[] out = table.clone();
    int found = 0;
    for (java.nio.charset.Charset cs : List.of(StandardCharsets.UTF_8, StandardCharsets.UTF_16LE)) {
      byte[] from = PLACEHOLDER.getBytes(cs);
      byte[] to = id.getBytes(cs);
      for (int i : find(table, from)) {
        System.arraycopy(to, 0, out, i, to.length);
        found++;
      }
    }
    if (found != 1) {
      throw new IllegalStateException(entry + " holds the Crashlytics placeholder " + found + " times, not once");
    }
    return out;
  }

  /** A resource archive with the id written into its resource table; every other entry as it was. */
  static void patchArchive(Path in, Path out, String id) throws Exception {
    int tables = 0;
    try (ZipFile zf = new ZipFile(in.toFile()); ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(out))) {
      Enumeration<? extends ZipEntry> entries = zf.entries();
      while (entries.hasMoreElements()) {
        ZipEntry e = entries.nextElement();
        byte[] data;
        try (InputStream is = zf.getInputStream(e)) {
          data = is.readAllBytes();
        }
        if (e.getName().equals("resources.arsc") || e.getName().equals("resources.pb")) {
          data = patchTable(data, id, in.getFileName() + "!" + e.getName());
          tables++;
        }
        ZipEntry n = new ZipEntry(e.getName());
        n.setTime(e.getTime());
        n.setMethod(e.getMethod());
        if (e.getMethod() == ZipEntry.STORED) {
          CRC32 crc = new CRC32();
          crc.update(data);
          n.setSize(data.length);
          n.setCompressedSize(data.length);
          n.setCrc(crc.getValue());
        }
        zos.putNextEntry(n);
        zos.write(data);
        zos.closeEntry();
      }
    }
    if (tables != 1) throw new IllegalStateException(in + " has " + tables + " resource tables, not one");
  }

  /**
   * `crashlyticsid --application-id <id> --mapping <mapping.txt> [--out <values.xml>] [--patch <in> <out>]...`:
   * the id of the mapping file, as a values file and written into resource archives.
   */
  static int id(List<String> args, PrintStream err) throws Exception {
    ToolArgs a = new ToolArgs(args, List.of());
    String id = mappingFileId(a.one("--application-id"), Files.readAllBytes(Paths.get(a.one("--mapping"))));
    if (a.has("--out")) {
      Path out = Paths.get(a.one("--out"));
      Files.createDirectories(out.toAbsolutePath().getParent());
      Files.writeString(out, values(id), StandardCharsets.UTF_8);
    }
    List<String> ins = a.all("--patch-in");
    List<String> outs = a.all("--patch-out");
    if (ins.size() != outs.size()) throw new IllegalArgumentException("--patch-in and --patch-out differ in number");
    for (int i = 0; i < ins.size(); i++) patchArchive(Paths.get(ins.get(i)), Paths.get(outs.get(i)), id);
    return 0;
  }
}
