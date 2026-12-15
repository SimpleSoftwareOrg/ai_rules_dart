// Parallel deflate of bundletool's stored app bundle. Kept apart from Bundle.java, which needs
// bundletool, so that unit tests can exercise it on any host.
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
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.zip.Deflater;

final class BundleDeflate {
  private BundleDeflate() {}

  static final long ZIP32_LIMIT = 0xffffffffL;

  /**
   * Rewrites `stored` (a zip archive written with stored entries) into `out` with every entry
   * deflated in parallel, in the exact order `stored` lists them, matching `java.util.zip.ZipOutputStream`
   * framing byte-for-byte (default compression, data descriptors, UTF-8 flag, preserved DOS times).
   */
  static void deflate(Path stored, Path out) throws IOException {
    deflate(stored, out, ZIP32_LIMIT);
  }

  static void deflate(Path stored, Path out, long maxOffset) throws IOException {
    try (ZipArchive.ZipIn in = new ZipArchive.ZipIn(stored)) {
      List<ZipArchive.Entry> es = in.entries;
      int n = es.size();
      if (n >= 0xffff) {
        throw new IOException("app bundle has " + n + " entries: zip64 is not written here");
      }
      for (ZipArchive.Entry e : es) {
        if (e.method != 0 && e.method != 8) {
          throw new IOException(stored + ": unsupported compression method " + e.method + " for " + e.name);
        }
        if (e.usize >= ZIP32_LIMIT) {
          throw new IOException("app bundle entry " + e.name + " is 4 GB or larger: zip64 is not written here");
        }
      }
      try (FileChannel ch = FileChannel.open(out, StandardOpenOption.CREATE, StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING)) {
        deflateEntries(in, ch, es, maxOffset);
      } catch (Throwable t) {
        try {
          Files.deleteIfExists(out);
        } catch (IOException suppressed) {
          t.addSuppressed(suppressed);
        }
        throw t;
      }
    }
  }

  private static void deflateEntries(ZipArchive.ZipIn in, FileChannel ch, List<ZipArchive.Entry> es, long maxOffset)
      throws IOException {
    int n = es.size();
    if (n == 0) {
      writeEnd(ch, new byte[0], 0, 0);
      return;
    }
    int threads = Math.min(n, Math.max(1, Runtime.getRuntime().availableProcessors()));
    ExecutorService pool = Executors.newFixedThreadPool(threads);
    try {
      Future<byte[]>[] packed = submitLargestFirst(pool, in, es);
      ByteArrayOutputStream cen = new ByteArrayOutputStream();
      long pos = 0;
      for (int i = 0; i < n; i++) {
        ZipArchive.Entry e = es.get(i);
        byte[] data = awaitResult(packed[i]);
        packed[i] = null;
        if (pos >= maxOffset) {
          throw new IOException("app bundle over 4 GB: zip64 is not written here");
        }
        long len = writeEntry(ch, cen, e, in.dosTime(e), data, pos);
        pos += len;
        if (pos >= maxOffset) {
          throw new IOException("app bundle over 4 GB: zip64 is not written here");
        }
      }
      writeEnd(ch, cen.toByteArray(), n, pos);
    } finally {
      pool.shutdownNow();
    }
  }

  @SuppressWarnings("unchecked")
  private static Future<byte[]>[] submitLargestFirst(ExecutorService pool, ZipArchive.ZipIn in, List<ZipArchive.Entry> es) {
    int n = es.size();
    Future<byte[]>[] packed = new Future[n];
    Integer[] order = new Integer[n];
    for (int i = 0; i < n; i++) order[i] = i;
    Arrays.sort(order, (x, y) -> Long.compare(es.get(y).usize, es.get(x).usize));
    for (int i : order) {
      ZipArchive.Entry e = es.get(i);
      packed[i] = pool.submit(() -> {
        if (e.method == 8) return in.raw(e); // already deflated by bundletool (directories)
        return ZipArchive.deflate(in.content(e), Deflater.DEFAULT_COMPRESSION);
      });
    }
    return packed;
  }

  private static long writeEntry(FileChannel ch, ByteArrayOutputStream cen, ZipArchive.Entry e, int dosTime, byte[] data, long pos)
      throws IOException {
    byte[] name = e.name.getBytes(StandardCharsets.UTF_8);
    ByteBuffer h = ByteBuffer.allocate(30 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    h.putInt(0x04034b50).putShort((short) 20).putShort((short) 0x0808).putShort((short) 8).putInt(dosTime);
    h.putInt(0).putInt(0).putInt(0).putShort((short) name.length).putShort((short) 0).put(name);
    h.flip();

    ByteBuffer d = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN);
    d.putInt(0x08074b50).putInt((int) e.crc).putInt(data.length).putInt((int) e.usize);
    d.flip();

    ByteBuffer c = ByteBuffer.allocate(46 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    c.putInt(0x02014b50).putShort((short) 20).putShort((short) 20).putShort((short) 0x0808).putShort((short) 8).putInt(dosTime);
    c.putInt((int) e.crc).putInt(data.length).putInt((int) e.usize).putShort((short) name.length);
    c.putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0).putInt(0).putInt((int) pos).put(name);
    cen.write(c.array());

    writeAll(ch, h, ByteBuffer.wrap(data), d);
    return 30L + name.length + data.length + 16L;
  }

  private static void writeEnd(FileChannel ch, byte[] cd, int count, long cdOffset) throws IOException {
    ByteBuffer end = ByteBuffer.allocate(22).order(ByteOrder.LITTLE_ENDIAN);
    end.putInt(0x06054b50).putShort((short) 0).putShort((short) 0).putShort((short) count).putShort((short) count);
    end.putInt(cd.length).putInt((int) cdOffset).putShort((short) 0);
    end.flip();
    writeAll(ch, ByteBuffer.wrap(cd), end);
  }

  private static void writeAll(FileChannel ch, ByteBuffer... bufs) throws IOException {
    int idx = 0;
    while (idx < bufs.length) {
      if (!bufs[idx].hasRemaining()) {
        idx++;
        continue;
      }
      ch.write(bufs, idx, bufs.length - idx);
    }
  }

  private static byte[] awaitResult(Future<byte[]> future) throws IOException {
    try {
      return future.get();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new IOException("interrupted while deflating app bundle", e);
    } catch (ExecutionException e) {
      Throwable cause = e.getCause();
      if (cause instanceof IOException) throw (IOException) cause;
      if (cause instanceof RuntimeException) throw (RuntimeException) cause;
      if (cause instanceof Error) throw (Error) cause;
      throw new IOException(cause);
    }
  }
}
