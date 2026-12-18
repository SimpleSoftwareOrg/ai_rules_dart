// Parallel bundle deflater (see BundleDeflate.java), checked on any host: byte-for-byte parity
// with java.util.zip.ZipOutputStream, entry order and DOS timestamps preserved, and zip64/error
// guards.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ConcurrentHashMap;
import java.util.zip.CRC32;
import java.util.zip.Deflater;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

public final class BundleDeflateTest {
  private static int failures = 0;

  private static void check(boolean ok, String message) {
    if (!ok) {
      System.err.println("FAIL: " + message);
      failures++;
    }
  }

  private static final class Spec {
    final String name;
    final byte[] data;
    final long timeMs;
    final boolean alreadyDeflated;

    Spec(String name, byte[] data, long timeMs, boolean alreadyDeflated) {
      this.name = name;
      this.data = data;
      this.timeMs = timeMs;
      this.alreadyDeflated = alreadyDeflated;
    }
  }

  /** Writes a stored zip (with optional already-deflated entries, as bundletool emits directories) and the ZipOutputStream reference. */
  private static void writePair(Path stored, Path expected, List<Spec> specs) throws IOException {
    try (ZipOutputStream zs = new ZipOutputStream(Files.newOutputStream(stored));
        ZipOutputStream ze = new ZipOutputStream(Files.newOutputStream(expected))) {
      for (Spec s : specs) {
        ZipEntry se = new ZipEntry(s.name);
        se.setTime(s.timeMs);
        if (s.alreadyDeflated) {
          se.setMethod(ZipEntry.DEFLATED);
          zs.putNextEntry(se);
          zs.write(s.data);
          zs.closeEntry();
        } else {
          CRC32 crc = new CRC32();
          crc.update(s.data);
          se.setMethod(ZipEntry.STORED);
          se.setSize(s.data.length);
          se.setCompressedSize(s.data.length);
          se.setCrc(crc.getValue());
          zs.putNextEntry(se);
          zs.write(s.data);
          zs.closeEntry();
        }

        ZipEntry ee = new ZipEntry(s.name);
        ee.setTime(s.timeMs);
        ee.setMethod(ZipEntry.DEFLATED);
        ze.putNextEntry(ee);
        ze.write(s.data);
        ze.closeEntry();
      }
    }
  }

  private static void byteForByte(Path dir) throws Exception {
    Random rng = new Random(42);
    byte[] randomBytes = new byte[128 * 1024];
    rng.nextBytes(randomBytes);

    byte[] compressible = ("hello android app bundle!\n".repeat(20_000)).getBytes(StandardCharsets.UTF_8);
    byte[] medium = ("dex-payload-chunk-".repeat(2000)).getBytes(StandardCharsets.UTF_8);
    byte[] tiny = new byte[] {1, 2, 3};

    List<Spec> specs = List.of(
        new Spec("BundleConfig.pb", tiny, 1700000000000L, false),
        new Spec("base/", new byte[0], 1700000002000L, true),
        new Spec("base/empty.txt", new byte[0], 1700000004000L, false),
        new Spec("base/lib/arm64-v8a/librandom.so", randomBytes, 1710000000000L, false),
        new Spec("base/dex/classes.dex", compressible, 1720000000000L, false),
        new Spec("base/assets/café.txt", "café".getBytes(StandardCharsets.UTF_8), 1600000000000L, false),
        new Spec("base/assets/日本語/データ.bin", medium, 1650000000000L, false),
        new Spec("base/assets/🚀.txt", "rocket".getBytes(StandardCharsets.UTF_8), 1680000000000L, false),
        new Spec("BUNDLE-METADATA/com.android.tools.build.libraries/dependencies.pb", new byte[] {42}, 1690000000000L, false)
    );

    Path stored = dir.resolve("stored.aab");
    Path expected = dir.resolve("expected.aab");
    Path actual = dir.resolve("actual.aab");
    writePair(stored, expected, specs);

    BundleDeflate.deflate(stored, actual);

    byte[] expBytes = Files.readAllBytes(expected);
    byte[] actBytes = Files.readAllBytes(actual);
    check(Arrays.equals(expBytes, actBytes),
        "byte-for-byte parity with ZipOutputStream (expected " + expBytes.length + " bytes, got " + actBytes.length + " bytes)");

    // Verify order, contents, and DOS timestamps via ZipFile and ZipArchive.ZipIn.
    List<String> expectedNames = specs.stream().map(s -> s.name).toList();
    List<String> actualNames = new ArrayList<>();
    try (ZipFile zf = new ZipFile(actual.toFile())) {
      Enumeration<? extends ZipEntry> e = zf.entries();
      int idx = 0;
      while (e.hasMoreElements()) {
        ZipEntry ze = e.nextElement();
        actualNames.add(ze.getName());
        check(ze.getMethod() == ZipEntry.DEFLATED, "entry " + ze.getName() + " should be DEFLATED");
        byte[] content = zf.getInputStream(ze).readAllBytes();
        check(Arrays.equals(specs.get(idx).data, content), "content mismatch for " + ze.getName());
        idx++;
      }
    }
    check(actualNames.equals(expectedNames), "entry order preserved: " + actualNames);

    try (ZipArchive.ZipIn inStored = new ZipArchive.ZipIn(stored);
        ZipArchive.ZipIn inActual = new ZipArchive.ZipIn(actual)) {
      check(inStored.entries.size() == inActual.entries.size(), "entry count matches");
      for (int i = 0; i < inStored.entries.size(); i++) {
        check(inStored.dosTime(inStored.entries.get(i)) == inActual.dosTime(inActual.entries.get(i)),
            "dosTime preserved for " + inStored.entries.get(i).name);
      }
    }
  }

  private static void singleEntry(Path dir) throws IOException {
    Path stored = dir.resolve("single_stored.aab");
    Path expected = dir.resolve("single_expected.aab");
    Path actual = dir.resolve("single_actual.aab");
    writePair(stored, expected, List.of(
        new Spec("base/manifest/AndroidManifest.xml", "<manifest/>".getBytes(StandardCharsets.UTF_8), 1700000000000L, false)
    ));
    BundleDeflate.deflate(stored, actual);
    check(Arrays.equals(Files.readAllBytes(expected), Files.readAllBytes(actual)),
        "single-entry archive matches ZipOutputStream byte-for-byte");
  }

  private static void emptyArchive(Path dir) throws IOException {
    Path stored = dir.resolve("empty_stored.aab");
    Path expected = dir.resolve("empty_expected.aab");
    Path actual = dir.resolve("empty_actual.aab");
    writePair(stored, expected, List.of());
    BundleDeflate.deflate(stored, actual);
    byte[] expBytes = Files.readAllBytes(expected);
    byte[] actBytes = Files.readAllBytes(actual);
    check(expBytes.length == 22 && Arrays.equals(expBytes, actBytes),
        "empty archive matches ZipOutputStream byte-for-byte (len=" + actBytes.length + ")");
  }

  private static void orderPreservedSizesReversed(Path dir) throws IOException {
    // Smallest first, largest in the middle, medium last: submission is largest-first, output must keep input order.
    byte[] large = ("A".repeat(1024 * 1024)).getBytes(StandardCharsets.UTF_8);
    byte[] medium = ("B".repeat(64 * 1024)).getBytes(StandardCharsets.UTF_8);
    byte[] small = new byte[] {7};
    Path stored = dir.resolve("order_stored.aab");
    Path expected = dir.resolve("order_expected.aab");
    Path actual = dir.resolve("order_actual.aab");
    writePair(stored, expected, List.of(
        new Spec("first-small", small, 1700000000000L, false),
        new Spec("second-large", large, 1700000002000L, false),
        new Spec("third-medium", medium, 1700000004000L, false)
    ));
    BundleDeflate.deflate(stored, actual);
    check(Arrays.equals(Files.readAllBytes(expected), Files.readAllBytes(actual)),
        "order preserved with largest-first parallel scheduling");
  }

  private static void zip64Guards(Path dir) throws IOException {
    // 1. Over 65534 entries (65535 triggers ZIP64 in ZipOutputStream / EOCD count == 0xffff).
    Path many = dir.resolve("many.aab");
    try (ZipOutputStream zs = new ZipOutputStream(Files.newOutputStream(many))) {
      for (int i = 0; i < 65535; i++) {
        ZipEntry e = new ZipEntry("e" + i);
        e.setMethod(ZipEntry.STORED);
        e.setSize(0);
        e.setCompressedSize(0);
        e.setCrc(0);
        zs.putNextEntry(e);
        zs.closeEntry();
      }
    }
    Path manyOut = dir.resolve("many_out.aab");
    expectThrowsZip64("65535 entries rejected", () -> BundleDeflate.deflate(many, manyOut), manyOut);

    // 2. Output offset hits ZIP32 limit (tested with an explicit maxOffset boundary).
    Path smallStored = dir.resolve("limit_stored.aab");
    Path smallExpected = dir.resolve("limit_expected.aab");
    writePair(smallStored, smallExpected, List.of(
        new Spec("a.txt", "hello".getBytes(StandardCharsets.UTF_8), 1700000000000L, false),
        new Spec("b.txt", "world".getBytes(StandardCharsets.UTF_8), 1700000000000L, false)
    ));
    long expectedDataEnd = Files.size(smallExpected) - (2 * (46 + 5) + 22);
    Path okAtBoundary = dir.resolve("limit_ok.aab");
    BundleDeflate.deflate(smallStored, okAtBoundary, expectedDataEnd + 1);
    check(Arrays.equals(Files.readAllBytes(smallExpected), Files.readAllBytes(okAtBoundary)),
        "succeeds when pos < maxOffset");

    Path failAtBoundary = dir.resolve("limit_fail.aab");
    expectThrowsZip64("output >= maxOffset rejected and cleaned up",
        () -> BundleDeflate.deflate(smallStored, failAtBoundary, expectedDataEnd), failAtBoundary);

    // 3. Synthetic CEN entry with ZIP64 sentinel usize (0xffffffffL).
    Path zip64Entry = dir.resolve("zip64_entry.aab");
    writeSyntheticSingleEntryZip(zip64Entry, 0, 0xffffffffL, 0, 0);
    Path zip64EntryOut = dir.resolve("zip64_entry_out.aab");
    expectThrowsZip64("entry with 0xffffffff usize rejected",
        () -> BundleDeflate.deflate(zip64Entry, zip64EntryOut), zip64EntryOut);

    // 4. Synthetic EOCD with ZIP64 sentinel cdSize (0xffffffffL).
    Path zip64Cd = dir.resolve("zip64_cd.aab");
    ByteBuffer eocd = ByteBuffer.allocate(22).order(ByteOrder.LITTLE_ENDIAN);
    eocd.putInt(0x06054b50).putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0);
    eocd.putInt(0xffffffff).putInt(0).putShort((short) 0);
    Files.write(zip64Cd, eocd.array());
    Path zip64CdOut = dir.resolve("zip64_cd_out.aab");
    expectThrowsZip64("EOCD with 0xffffffff cdSize rejected",
        () -> BundleDeflate.deflate(zip64Cd, zip64CdOut), zip64CdOut);
  }

  private static void errorHandling(Path dir) throws IOException {
    // Unsupported compression method (99) fails cleanly and cleans up output.
    Path badMethod = dir.resolve("bad_method.aab");
    writeSyntheticSingleEntryZip(badMethod, 99, 1, 1, 0);
    Path badMethodOut = dir.resolve("bad_method_out.aab");
    try {
      BundleDeflate.deflate(badMethod, badMethodOut);
      check(false, "unsupported compression method should fail");
    } catch (IOException expected) {
      check(expected.getMessage().contains("unsupported compression method"),
          "unsupported method message: " + expected.getMessage());
      check(!Files.exists(badMethodOut), "output file removed on error");
    }

    // Truncated entry data in worker propagates IOException cleanly and cleans up output.
    Path truncated = dir.resolve("truncated.aab");
    writePair(truncated, dir.resolve("unused.aab"), List.of(
        new Spec("big.bin", ("xyz".repeat(1000)).getBytes(StandardCharsets.UTF_8), 1700000000000L, false)
    ));
    // Corrupt the stored file by making its csize larger than actual file length while keeping valid CEN/EOCD?
    // Even simpler: craft a minimal zip where local header + data is shorter than csize.
    Path truncatedZip = dir.resolve("truncated_worker.aab");
    writeSyntheticSingleEntryZip(truncatedZip, 0, 100, 100, 0);
    Path truncatedOut = dir.resolve("truncated_out.aab");
    try {
      BundleDeflate.deflate(truncatedZip, truncatedOut);
      check(false, "truncated entry should fail in worker");
    } catch (IOException expected) {
      check(expected.getMessage().contains("truncated"), "worker IOException propagated: " + expected.getMessage());
      check(!Files.exists(truncatedOut), "output file removed after worker failure");
    }
  }

  @FunctionalInterface
  private interface ThrowingRunnable {
    void run() throws Exception;
  }

  private static void expectThrowsZip64(String label, ThrowingRunnable r, Path out) {
    try {
      r.run();
      check(false, label + ": expected IOException");
    } catch (IOException e) {
      check(e.getMessage() != null && e.getMessage().toLowerCase().contains("zip64"),
          label + ": expected zip64 message, got: " + e.getMessage());
      check(!Files.exists(out), label + ": output file should not remain after failure");
    } catch (Exception e) {
      check(false, label + ": unexpected exception " + e);
    }
  }

  private static void writeSyntheticSingleEntryZip(Path out, int method, long usize, long csize, long headerOffset)
      throws IOException {
    byte[] name = "x".getBytes(StandardCharsets.UTF_8);
    ByteBuffer lfh = ByteBuffer.allocate(30 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    lfh.putInt(0x04034b50).putShort((short) 20).putShort((short) 0).putShort((short) method).putInt(0);
    lfh.putInt(0).putInt((int) csize).putInt((int) usize).putShort((short) name.length).putShort((short) 0).put(name);

    int cdOff = lfh.capacity();
    ByteBuffer cen = ByteBuffer.allocate(46 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    cen.putInt(0x02014b50).putShort((short) 20).putShort((short) 20).putShort((short) 0).putShort((short) method).putInt(0);
    cen.putInt(0).putInt((int) csize).putInt((int) usize).putShort((short) name.length);
    cen.putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0).putInt(0).putInt((int) headerOffset).put(name);

    ByteBuffer eocd = ByteBuffer.allocate(22).order(ByteOrder.LITTLE_ENDIAN);
    eocd.putInt(0x06054b50).putShort((short) 0).putShort((short) 0).putShort((short) 1).putShort((short) 1);
    eocd.putInt(cen.capacity()).putInt(cdOff).putShort((short) 0);

    try (FileChannel ch = FileChannel.open(out, StandardOpenOption.CREATE, StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING)) {
      lfh.flip();
      cen.flip();
      eocd.flip();
      ch.write(new ByteBuffer[] {lfh, cen, eocd});
    }
  }

  public static void main(String[] args) throws Exception {
    String tmpEnv = System.getenv("TEST_TMPDIR");
    Path dir = tmpEnv != null ? Files.createTempDirectory(Path.of(tmpEnv), "bundle-deflate")
        : Files.createTempDirectory("bundle-deflate");

    byteForByte(dir);
    singleEntry(dir);
    emptyArchive(dir);
    orderPreservedSizesReversed(dir);
    zip64Guards(dir);
    errorHandling(dir);
    observerHooks(dir);

    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }

  private static void observerHooks(Path dir) throws Exception {
    byte[] manifestBytes = "Manifest-Version: 1.0\r\n\r\n".getBytes(StandardCharsets.UTF_8);
    byte[] appBytes = "hello-bundle".getBytes(StandardCharsets.UTF_8);
    byte[] predeflatedBytes = "predeflated-payload".repeat(10).getBytes(StandardCharsets.UTF_8);
    List<Spec> specs = List.of(
        new Spec("base/", new byte[0], 1750000000000L, true), // newest overall, but SKIPped
        new Spec("META-INF/MANIFEST.MF", manifestBytes, 1740000000000L, false), // INSPECT_ONLY
        new Spec("base/a.txt", appBytes, 1700000000000L, false), // INCLUDE
        new Spec("base/b.txt", predeflatedBytes, 1710000000000L, true)); // INCLUDE + already deflated (newest included)
    Path stored = dir.resolve("obs_stored.aab");
    Path actual = dir.resolve("obs_actual.aab");
    writePair(stored, dir.resolve("obs_unused.aab"), specs);

    Map<String, byte[]> inspected = new ConcurrentHashMap<>();
    int[] finishArgs = new int[3];
    BundleDeflate.deflate(stored, actual, BundleDeflate.ZIP32_LIMIT, new BundleDeflate.Observer() {
      @Override
      public Action prepare(int index, ZipArchive.Entry entry) {
        if ("base/".equals(entry.name)) return Action.SKIP;
        if ("META-INF/MANIFEST.MF".equals(entry.name)) return Action.INSPECT_ONLY;
        return Action.INCLUDE;
      }

      @Override
      public void inspect(int index, ZipArchive.Entry entry, byte[] uncompressed) {
        inspected.put(entry.name, uncompressed);
      }

      @Override
      public BundleDeflate.Result finish(
          FileChannel ch, ByteArrayOutputStream cen, int count, long pos, int newestTime, int newestDate, long maxOffset)
          throws IOException {
        finishArgs[0] = count;
        finishArgs[1] = newestTime;
        finishArgs[2] = newestDate;
        byte[] sig = "sig-bytes".getBytes(StandardCharsets.UTF_8);
        CRC32 crc = new CRC32();
        crc.update(sig);
        byte[] packed = ZipArchive.deflate(sig, Deflater.BEST_COMPRESSION);
        int dosTime = ((newestDate & 0xffff) << 16) | (newestTime & 0xffff);
        pos += BundleDeflate.writeDeflatedEntry(ch, cen, "META-INF/TEST.SF", dosTime, crc.getValue(), packed, sig.length, pos);
        return new BundleDeflate.Result(count + 1, pos);
      }
    });

    check(finishArgs[0] == 2, "observer finish sees count of INCLUDE entries only (got " + finishArgs[0] + ")");
    check(Arrays.equals(inspected.get("META-INF/MANIFEST.MF"), manifestBytes), "INSPECT_ONLY received uncompressed bytes");
    check(Arrays.equals(inspected.get("base/a.txt"), appBytes), "INCLUDE stored entry inspected");
    check(Arrays.equals(inspected.get("base/b.txt"), predeflatedBytes), "INCLUDE already-deflated entry inflated and inspected");
    check(!inspected.containsKey("base/"), "SKIPped entry not inspected");

    Map<String, byte[]> got = new LinkedHashMap<>();
    try (ZipFile zf = new ZipFile(actual.toFile())) {
      for (Enumeration<? extends ZipEntry> e = zf.entries(); e.hasMoreElements();) {
        ZipEntry ze = e.nextElement();
        got.put(ze.getName(), zf.getInputStream(ze).readAllBytes());
      }
    }
    check(List.copyOf(got.keySet()).equals(List.of("base/a.txt", "base/b.txt", "META-INF/TEST.SF")),
        "output entries match INCLUDE + finish additions: " + got.keySet());
    check(Arrays.equals(got.get("META-INF/TEST.SF"), "sig-bytes".getBytes(StandardCharsets.UTF_8)),
        "writeDeflatedEntry content round-trips");
    try (ZipArchive.ZipIn inActual = new ZipArchive.ZipIn(actual)) {
      int bTime = inActual.dosTime(inActual.entries.get(1));
      int sfTime = inActual.dosTime(inActual.entries.get(2));
      check(bTime == sfTime, "finish newestTime/newestDate came from newest INCLUDE entry, not SKIP or INSPECT_ONLY");
    }

    // Empty / all-skipped archive with observer falls back to DOS date 14881, time 0.
    Path onlyDirStored = dir.resolve("obs_onlydir_stored.aab");
    Path onlyDirActual = dir.resolve("obs_onlydir_actual.aab");
    writePair(onlyDirStored, dir.resolve("obs_onlydir_unused.aab"), List.of(new Spec("base/", new byte[0], 1750000000000L, true)));
    int[] emptyArgs = new int[3];
    BundleDeflate.deflate(onlyDirStored, onlyDirActual, BundleDeflate.ZIP32_LIMIT, new BundleDeflate.Observer() {
      @Override
      public Action prepare(int index, ZipArchive.Entry entry) {
        return Action.SKIP;
      }

      @Override
      public void inspect(int index, ZipArchive.Entry entry, byte[] uncompressed) {}

      @Override
      public BundleDeflate.Result finish(
          FileChannel ch, ByteArrayOutputStream cen, int count, long pos, int newestTime, int newestDate, long maxOffset)
          throws IOException {
        emptyArgs[0] = count;
        emptyArgs[1] = newestTime;
        emptyArgs[2] = newestDate;
        byte[] sig = "empty-sig".getBytes(StandardCharsets.UTF_8);
        CRC32 crc = new CRC32();
        crc.update(sig);
        byte[] packed = ZipArchive.deflate(sig, Deflater.BEST_COMPRESSION);
        int dosTime = ((newestDate & 0xffff) << 16) | (newestTime & 0xffff);
        pos += BundleDeflate.writeDeflatedEntry(ch, cen, "META-INF/EMPTY.SF", dosTime, crc.getValue(), packed, sig.length, pos);
        return new BundleDeflate.Result(count + 1, pos);
      }
    });
    check(emptyArgs[0] == 0 && emptyArgs[1] == 0 && emptyArgs[2] == 14881,
        "all-skipped fallback DOS timestamp matches apksig (time=" + emptyArgs[1] + ", date=" + emptyArgs[2] + ")");

    // Observer exception cleans up output file.
    Path failOut = dir.resolve("obs_fail.aab");
    try {
      BundleDeflate.deflate(stored, failOut, BundleDeflate.ZIP32_LIMIT, new BundleDeflate.Observer() {
        @Override
        public Action prepare(int index, ZipArchive.Entry entry) {
          return Action.INCLUDE;
        }

        @Override
        public void inspect(int index, ZipArchive.Entry entry, byte[] uncompressed) throws IOException {
          throw new IOException("boom in inspect");
        }

        @Override
        public BundleDeflate.Result finish(
            FileChannel ch, ByteArrayOutputStream cen, int count, long pos, int newestTime, int newestDate, long maxOffset) {
          return new BundleDeflate.Result(count, pos);
        }
      });
      check(false, "observer exception should propagate");
    } catch (IOException expected) {
      check(expected.getMessage().contains("boom in inspect"), "observer error propagated: " + expected.getMessage());
      check(!Files.exists(failOut), "output file removed on observer failure");
    }
  }
}
