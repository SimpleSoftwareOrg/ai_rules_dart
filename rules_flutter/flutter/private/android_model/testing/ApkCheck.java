// Checks built APKs: what they hold, how it is stored, and that they are signed. Used by the tests of
// the Android e2e workspaces (see apk_test.bzl); it reads the files a build produced, nothing else.
//
//   ApkCheck --apk app.apk [--split name=split.apk ...] [--class Lpkg/Name; ...] [--no-class ...]
//            [--entry path ...] [--no-entry glob ...] [--split-class name=Lpkg/Name; ...]
//            [--version-name 1.0.0] [--version-code 4] [--badging "application-label:'Name'" ...]
//            [--string name=regex ...] [--string-file name=values.xml ...] [--aapt2 path] [--certificate-sha256 AB:CD:...] [--page-size true|false]
//   ApkCheck --bundle app.aab [--entry path ...] [--no-entry glob ...] [--version-name 1.0.0]
//            [--version-code 4] [--aapt2 path] [--signed false] [--certificate-sha256 AB:CD:...] [--page-size true|false]
package rules_flutter.android.testing;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.PathMatcher;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;
import rules_flutter.android.PageSize;

public final class ApkCheck {
  private static final List<String> failures = new ArrayList<>();

  // False for a release left unsigned by the build (its key signs it outside the build).
  private static boolean expectSigned = true;

  // The SHA-256 fingerprint of the certificate every signature must carry (hex, colons allowed), or null.
  private static String expectCertificate = null;

  private static void check(boolean ok, String message) {
    if (!ok) failures.add(message);
  }

  static String fingerprint(byte[] der) throws Exception {
    return java.util.HexFormat.ofDelimiter(":").withUpperCase().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(der));
  }

  private static void checkCertificate(String path, List<byte[]> certificates) throws Exception {
    if (expectCertificate == null || !expectSigned) return;
    String want = expectCertificate.replace(":", "").toUpperCase(java.util.Locale.ROOT);
    List<String> got = new ArrayList<>();
    for (byte[] c : certificates) got.add(fingerprint(c));
    check(got.size() == 1 && got.get(0).replace(":", "").equals(want), path + " is signed with " + got + ", not with the certificate " + expectCertificate);
  }

  private static ByteBuffer lengthPrefixed(ByteBuffer b) {
    int n = b.getInt();
    ByteBuffer s = b.slice(b.position(), n).order(ByteOrder.LITTLE_ENDIAN);
    b.position(b.position() + n);
    return s;
  }

  /** The certificates of the v2 signers (block id 0x7109871a) of an APK Signing Block. */
  static List<byte[]> v2Certificates(byte[] block) {
    List<byte[]> out = new ArrayList<>();
    ByteBuffer b = ByteBuffer.wrap(block).order(ByteOrder.LITTLE_ENDIAN);
    for (int at = 8; at + 12 <= block.length - 24;) {
      long length = b.getLong(at);
      if (b.getInt(at + 8) == 0x7109871a) {
        ByteBuffer signers = lengthPrefixed(b.slice(at + 12, (int) length - 4).order(ByteOrder.LITTLE_ENDIAN));
        while (signers.hasRemaining()) {
          ByteBuffer signedData = lengthPrefixed(lengthPrefixed(signers));
          lengthPrefixed(signedData); // digests
          ByteBuffer certificates = lengthPrefixed(signedData);
          while (certificates.hasRemaining()) {
            ByteBuffer c = lengthPrefixed(certificates);
            byte[] der = new byte[c.remaining()];
            c.get(der);
            out.add(der);
          }
        }
      }
      at += 8 + (int) length;
    }
    return out;
  }

  /** The class descriptors a dex file defines. */
  static List<String> dexClasses(byte[] dex) {
    ByteBuffer b = ByteBuffer.wrap(dex).order(ByteOrder.LITTLE_ENDIAN);
    int stringIdsOff = b.getInt(0x3c);
    int typeIdsOff = b.getInt(0x44);
    int classDefsSize = b.getInt(0x60);
    int classDefsOff = b.getInt(0x64);
    List<String> out = new ArrayList<>();
    for (int i = 0; i < classDefsSize; i++) {
      int type = b.getInt(classDefsOff + 32 * i);
      int off = b.getInt(stringIdsOff + 4 * b.getInt(typeIdsOff + 4 * type));
      while ((dex[off] & 0x80) != 0) off++; // the uleb128 length
      off++;
      int end = off;
      while (dex[end] != 0) end++;
      out.add(new String(dex, off, end - off, StandardCharsets.UTF_8));
    }
    return out;
  }

  private static final class Apk {
    final String path;
    final Map<String, ZipEntry> entries = new LinkedHashMap<>();
    final List<String> classes = new ArrayList<>();
    final Map<String, Long> dataOffsets = new HashMap<>();

    Apk(String path) throws Exception {
      this.path = path;
      try (ZipFile z = new ZipFile(path); RandomAccessFile raw = new RandomAccessFile(path, "r")) {
        // Local header offsets, from the central directory, for the alignment checks.
        long size = raw.length();
        byte[] tail = new byte[(int) Math.min(size, 65557)];
        raw.seek(size - tail.length);
        raw.readFully(tail);
        ByteBuffer t = ByteBuffer.wrap(tail).order(ByteOrder.LITTLE_ENDIAN);
        int eocd = tail.length - 22;
        while (eocd >= 0 && t.getInt(eocd) != 0x06054b50) eocd--;
        int count = t.getShort(eocd + 10) & 0xffff;
        long cdOffset = t.getInt(eocd + 16) & 0xffffffffL;
        byte[] cd = new byte[(int) (t.getInt(eocd + 12) & 0xffffffffL)];
        raw.seek(cdOffset);
        raw.readFully(cd);
        ByteBuffer c = ByteBuffer.wrap(cd).order(ByteOrder.LITTLE_ENDIAN);
        int p = 0;
        for (int i = 0; i < count; i++) {
          int n = c.getShort(p + 28) & 0xffff;
          int m = c.getShort(p + 30) & 0xffff;
          int k = c.getShort(p + 32) & 0xffff;
          long header = c.getInt(p + 42) & 0xffffffffL;
          String name = new String(cd, p + 46, n, StandardCharsets.UTF_8);
          byte[] local = new byte[30];
          raw.seek(header);
          raw.readFully(local);
          ByteBuffer l = ByteBuffer.wrap(local).order(ByteOrder.LITTLE_ENDIAN);
          dataOffsets.put(name, header + 30 + (l.getShort(26) & 0xffff) + (l.getShort(28) & 0xffff));
          p += 46 + n + m + k;
        }
        // The v2 signature is a block right before the central directory, ending with this magic.
        byte[] magic = new byte[16];
        raw.seek(cdOffset - 16);
        raw.readFully(magic);
        boolean signed = new String(magic, StandardCharsets.US_ASCII).equals("APK Sig Block 42");
        check(signed == expectSigned, path + (expectSigned ? " has no APK signature block (v2)" : " is signed, and the build should have left it unsigned"));
        if (signed && expectCertificate != null) {
          byte[] footer = new byte[24];
          raw.seek(cdOffset - 24);
          raw.readFully(footer);
          byte[] block = new byte[(int) ByteBuffer.wrap(footer, 0, 8).order(ByteOrder.LITTLE_ENDIAN).getLong() + 8];
          raw.seek(cdOffset - block.length);
          raw.readFully(block);
          checkCertificate(path, v2Certificates(block));
        }
        for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
          ZipEntry entry = e.nextElement();
          entries.put(entry.getName(), entry);
          pageSize(z, entry, path);
          appMetadata(z, entry, path);
          if (entry.getName().matches("classes\\d*\\.dex")) {
            try (InputStream in = z.getInputStream(entry)) {
              classes.addAll(dexClasses(in.readAllBytes()));
            }
          }
        }
      }
    }
  }

  // False for an app that packages a 64-bit library not ready for 16 KB pages on purpose.
  private static boolean checkPageSize = true;

  /** A 64-bit native library of an APK (`lib/<abi>/x.so`) or of a bundle module (`base/lib/<abi>/x.so`). */
  private static boolean library64(String entry) {
    return entry.matches("([^/]+/)?lib/(arm64-v8a|x86_64)/[^/]+\\.so");
  }

  /** The 16 KB page check of the build (PageSize), on what the build packaged. */
  private static void pageSize(ZipFile z, ZipEntry entry, String path) throws Exception {
    if (!checkPageSize || !library64(entry.getName())) return;
    byte[] content;
    try (InputStream in = z.getInputStream(entry)) {
      content = in.readAllBytes();
    }
    List<String> problems = PageSize.problems(ByteBuffer.wrap(content));
    check(problems.isEmpty(), entry.getName() + " in " + path + " is not ready for 16 KB memory pages: " + String.join("; ", problems));
  }

  /** AGP ends the lines of its marker file with a line feed on every host. */
  private static void appMetadata(ZipFile z, ZipEntry entry, String path) throws Exception {
    if (!entry.getName().endsWith("/app-metadata.properties")) return;
    try (InputStream in = z.getInputStream(entry)) {
      check(new String(in.readAllBytes(), StandardCharsets.UTF_8).indexOf('\r') < 0, entry.getName() + " in " + path + " has a carriage return");
    }
  }

  private static boolean synthetic(String cls) {
    return cls.contains("$$ExternalSynthetic") || cls.contains("$r8$") || cls.contains("/r8/");
  }

  public static void main(String[] args) throws Exception {
    Map<String, List<String>> opt = new HashMap<>();
    for (int i = 0; i + 1 < args.length; i += 2) opt.computeIfAbsent(args[i], k -> new ArrayList<>()).add(args[i + 1]);
    expectSigned = !opt.getOrDefault("--signed", List.of("true")).get(0).equals("false");
    expectCertificate = opt.containsKey("--certificate-sha256") ? opt.get("--certificate-sha256").get(0) : null;
    checkPageSize = !opt.getOrDefault("--page-size", List.of("true")).get(0).equals("false");
    if (opt.containsKey("--bundle")) {
      bundle(opt);
      return;
    }
    Apk apk = new Apk(opt.get("--apk").get(0));
    TreeSet<String> all = new TreeSet<>(apk.classes);
    check(all.size() == apk.classes.size(), apk.path + " defines " + (apk.classes.size() - all.size()) + " classes more than once");
    for (String c : opt.getOrDefault("--class", List.of())) check(all.contains(c), "class " + c + " is not in " + apk.path);
    for (String c : opt.getOrDefault("--no-class", List.of())) check(!all.contains(c), "class " + c + " is in " + apk.path);
    for (String e : opt.getOrDefault("--entry", List.of())) check(apk.entries.containsKey(e), "entry " + e + " is not in " + apk.path);
    for (String g : opt.getOrDefault("--no-entry", List.of())) {
      PathMatcher m = FileSystems.getDefault().getPathMatcher("glob:" + g);
      for (String e : apk.entries.keySet()) check(!m.matches(Paths.get(e)), "entry " + e + " (" + g + ") is in " + apk.path);
    }
    for (Map.Entry<String, ZipEntry> e : apk.entries.entrySet()) {
      String n = e.getKey();
      check(!n.endsWith(".class"), "class file " + n + " is in " + apk.path);
      if (n.startsWith("lib/") && n.endsWith(".so")) {
        // Native libraries are loaded from the APK: uncompressed and aligned to a 16 KB page.
        check(e.getValue().getMethod() == ZipEntry.STORED, n + " is compressed");
        check(apk.dataOffsets.get(n) % 16384 == 0, n + " is not aligned to 16 KB");
      } else if (e.getValue().getMethod() == ZipEntry.STORED) {
        check(apk.dataOffsets.get(n) % 4 == 0, n + " is stored and not aligned to 4 bytes");
      }
    }
    if (opt.containsKey("--version-name") || opt.containsKey("--version-code") || opt.containsKey("--badging")) {
      String badging = badging(opt.get("--aapt2").get(0), apk.path);
      checkVersion(opt, badging, apk.path);
      // A line of the badging, as aapt2 prints it (`application-label:'Name'`), checks what the merged manifest says.
      for (String line : opt.getOrDefault("--badging", List.of())) check(badging.lines().anyMatch(line::equals), apk.path + " has no badging line " + line + ":\n" + badging);
    }

    if (opt.containsKey("--string") || opt.containsKey("--string-file")) {
      // A string resource of the default configuration, as `aapt2 dump resources` prints it: the line
      // `resource 0x7f... string/<name>`, then its values, `() "<value>"` for the default one.
      Process p = new ProcessBuilder(opt.get("--aapt2").get(0), "dump", "resources", apk.path).redirectErrorStream(true).start();
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      p.getInputStream().transferTo(out);
      p.waitFor();
      List<String> lines = out.toString(StandardCharsets.UTF_8).lines().toList();
      List<String> wanted = new ArrayList<>(opt.getOrDefault("--string", List.of()));
      for (String s : opt.getOrDefault("--string-file", List.of())) {
        // The value a values file gives the string, exactly.
        String[] kv = s.split("=", 2);
        String xml = new String(java.nio.file.Files.readAllBytes(Paths.get(kv[1])), StandardCharsets.UTF_8);
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("<string name=\"" + java.util.regex.Pattern.quote(kv[0]) + "\"[^>]*>([^<]*)</string>").matcher(xml);
        check(m.find(), kv[1] + " has no string " + kv[0]);
        wanted.add(kv[0] + "=" + java.util.regex.Pattern.quote(m.find(0) ? m.group(1) : ""));
      }
      for (String s : wanted) {
        String[] kv = s.split("=", 2);
        String value = null;
        for (int i = 0; i < lines.size() && value == null; i++) {
          if (!lines.get(i).trim().matches("resource 0x[0-9a-f]+ string/" + java.util.regex.Pattern.quote(kv[0]))) continue;
          for (int j = i + 1; j < lines.size() && !lines.get(j).trim().startsWith("resource "); j++) {
            String v = lines.get(j).trim();
            if (v.startsWith("() \"") && v.endsWith("\"")) value = v.substring(4, v.length() - 1);
          }
        }
        check(value != null, "string resource " + kv[0] + " is not in " + apk.path);
        if (value != null) check(value.matches(kv[1]), "string resource " + kv[0] + " of " + apk.path + " is \"" + value + "\", which does not match " + kv[1]);
      }
    }

    // The splits: together the same app; each project's code in its own split.
    Map<String, Apk> splits = new LinkedHashMap<>();
    for (String s : opt.getOrDefault("--split", List.of())) {
      String[] kv = s.split("=", 2);
      splits.put(kv[0], new Apk(kv[1]));
    }
    if (!splits.isEmpty()) {
      TreeSet<String> inSplits = new TreeSet<>();
      TreeSet<String> entriesInSplits = new TreeSet<>();
      for (Apk s : splits.values()) {
        for (String c : s.classes) {
          check(synthetic(c) || inSplits.add(c), "class " + c + " is in two splits");
        }
        for (String e : s.entries.keySet()) {
          if (!e.equals("AndroidManifest.xml") && !e.matches("classes\\d*\\.dex")) entriesInSplits.add(e);
        }
      }
      TreeSet<String> wanted = new TreeSet<>(all);
      wanted.removeIf(ApkCheck::synthetic);
      inSplits.removeIf(ApkCheck::synthetic);
      TreeSet<String> missing = new TreeSet<>(wanted);
      missing.removeAll(inSplits);
      TreeSet<String> extra = new TreeSet<>(inSplits);
      extra.removeAll(wanted);
      check(missing.isEmpty(), missing.size() + " classes of the whole APK are in no split, for example " + missing.stream().limit(3).toList());
      check(extra.isEmpty(), extra.size() + " classes of the splits are not in the whole APK, for example " + extra.stream().limit(3).toList());
      TreeSet<String> wholeEntries = new TreeSet<>(apk.entries.keySet());
      wholeEntries.removeIf(e -> e.equals("AndroidManifest.xml") || e.matches("classes\\d*\\.dex"));
      check(wholeEntries.equals(entriesInSplits), "the splits and the whole APK hold different files: " + symmetric(wholeEntries, entriesInSplits));
      for (String sc : opt.getOrDefault("--split-class", List.of())) {
        String[] kv = sc.split("=", 2);
        for (Map.Entry<String, Apk> s : splits.entrySet()) {
          boolean has = s.getValue().classes.contains(kv[1]);
          check(has == s.getKey().equals(kv[0]), "class " + kv[1] + (has ? " is in split " : " is not in split ") + s.getKey());
        }
      }
      // Android installs splits together only when each has the base's versionCode.
      for (String v : opt.getOrDefault("--version-code", List.of())) {
        for (Map.Entry<String, Apk> s : splits.entrySet()) {
          String badging = badging(opt.get("--aapt2").get(0), s.getValue().path);
          check(badging.contains("versionCode='" + v + "'"), "split " + s.getKey() + " does not have versionCode " + v + ": " + badging.lines().findFirst().orElse(""));
        }
      }
      for (String se : opt.getOrDefault("--split-entry", List.of())) {
        String[] kv = se.split("=", 2);
        for (Map.Entry<String, Apk> s : splits.entrySet()) {
          boolean has = s.getValue().entries.containsKey(kv[1]);
          check(has == s.getKey().equals(kv[0]), "entry " + kv[1] + (has ? " is in split " : " is not in split ") + s.getKey());
        }
      }
    }
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok: " + all.size() + " classes, " + apk.entries.size() + " entries, " + splits.size() + " splits");
  }

  /** An app bundle: one module, `base`, with what bundletool needs, the entries asked for, signed as a jar. */
  private static void bundle(Map<String, List<String>> opt) throws Exception {
    String path = opt.get("--bundle").get(0);
    TreeSet<String> entries = new TreeSet<>();
    try (ZipFile z = new ZipFile(path)) {
      for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
        ZipEntry entry = e.nextElement();
        entries.add(entry.getName());
        pageSize(z, entry, path);
        appMetadata(z, entry, path);
      }
    }
    for (String e : List.of("BundleConfig.pb", "base/manifest/AndroidManifest.xml", "base/resources.pb", "base/dex/classes.dex")) {
      check(entries.contains(e), "entry " + e + " is not in " + path);
    }
    for (String e : opt.getOrDefault("--entry", List.of())) check(entries.contains(e), "entry " + e + " is not in " + path);
    for (String g : opt.getOrDefault("--no-entry", List.of())) {
      PathMatcher m = FileSystems.getDefault().getPathMatcher("glob:" + g);
      for (String e : entries) check(!m.matches(Paths.get(e)), "entry " + e + " (" + g + ") is in " + path);
    }
    if (opt.containsKey("--version-name") || opt.containsKey("--version-code")) {
      // aapt2 reads the manifest of the base module as an APK in the proto format: its manifest and
      // resource table at the root.
      String dir = System.getenv("TEST_TMPDIR");
      Path base = dir == null ? Files.createTempFile("base", ".apk") : Files.createTempFile(Path.of(dir), "base", ".apk");
      try (ZipFile z = new ZipFile(path); OutputStream os = Files.newOutputStream(base); ZipOutputStream out = new ZipOutputStream(os)) {
        for (String[] e : new String[][] {{"base/manifest/AndroidManifest.xml", "AndroidManifest.xml"}, {"base/resources.pb", "resources.pb"}}) {
          ZipEntry entry = z.getEntry(e[0]);
          if (entry == null) continue;
          out.putNextEntry(new ZipEntry(e[1]));
          try (InputStream in = z.getInputStream(entry)) {
            in.transferTo(out);
          }
          out.closeEntry();
        }
      }
      checkVersion(opt, badging(opt.get("--aapt2").get(0), base.toString()), path);
    }
    boolean signed = entries.stream().anyMatch(e -> e.startsWith("META-INF/") && e.endsWith(".SF"));
    check(signed == expectSigned, path + (expectSigned ? " is not signed" : " is signed, and the build should have left it unsigned"));
    if (signed && expectCertificate != null) {
      // Signed as a jar: the signer of the manifest's entries, verified.
      try (java.util.jar.JarFile jar = new java.util.jar.JarFile(new java.io.File(path), true)) {
        java.util.jar.JarEntry entry = jar.getJarEntry("base/manifest/AndroidManifest.xml");
        if (entry != null) {
          try (InputStream in = jar.getInputStream(entry)) {
            in.readAllBytes();
          }
          List<byte[]> certificates = new ArrayList<>();
          for (java.security.cert.Certificate c : entry.getCertificates() == null ? new java.security.cert.Certificate[0] : entry.getCertificates()) {
            certificates.add(c.getEncoded());
          }
          checkCertificate(path, certificates);
        }
      }
    }
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok: " + entries.size() + " entries");
  }

  /** What `aapt2 dump badging` prints for an APK. */
  private static String badging(String aapt2, String apk) throws Exception {
    Process p = new ProcessBuilder(aapt2, "dump", "badging", apk).redirectErrorStream(true).start();
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    p.getInputStream().transferTo(out);
    p.waitFor();
    return out.toString(StandardCharsets.UTF_8);
  }

  private static void checkVersion(Map<String, List<String>> opt, String badging, String path) {
    for (String v : opt.getOrDefault("--version-name", List.of())) check(badging.contains("versionName='" + v + "'"), path + " does not have versionName " + v + ": " + badging.lines().findFirst().orElse(""));
    for (String v : opt.getOrDefault("--version-code", List.of())) check(badging.contains("versionCode='" + v + "'"), path + " does not have versionCode " + v + ": " + badging.lines().findFirst().orElse(""));
  }

  private static String symmetric(TreeSet<String> a, TreeSet<String> b) {
    TreeSet<String> onlyA = new TreeSet<>(a);
    onlyA.removeAll(b);
    TreeSet<String> onlyB = new TreeSet<>(b);
    onlyB.removeAll(a);
    return "only in the whole APK " + onlyA.stream().limit(3).toList() + ", only in the splits " + onlyB.stream().limit(3).toList();
  }
}
