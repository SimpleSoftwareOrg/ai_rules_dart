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
   * Optional per-entry observer for streaming post-processing (such as JAR signing) during the
   * parallel deflate pass, kept free of external dependencies so unit tests run on any host.
   */
  interface Observer {
    enum Action { INCLUDE, INSPECT_ONLY, SKIP }

    /** Called on the coordinator thread in input order before workers start. */
    Action prepare(int index, ZipArchive.Entry entry) throws IOException;

    /** Called on a worker thread with the entry's uncompressed bytes (when not {@code SKIP}). */
    void inspect(int index, ZipArchive.Entry entry, byte[] uncompressed) throws IOException;

    /** Called on the writer thread after all entries are written, before writing the EOCD. */
    Result finish(FileChannel ch, ByteArrayOutputStream cen, int count, long pos, int newestTime, int newestDate, long maxOffset)
        throws IOException;
  }

  static final class Result {
    final int count;
    final long pos;

    Result(int count, long pos) {
      this.count = count;
      this.pos = pos;
    }
  }

  /**
   * Rewrites `stored` (a zip archive written with stored entries) into `out` with every entry
   * deflated in parallel, in the exact order `stored` lists them, matching `java.util.zip.ZipOutputStream`
   * framing byte-for-byte (default compression, data descriptors, UTF-8 flag, preserved DOS times).
   */
  static void deflate(Path stored, Path out) throws IOException {
    deflate(stored, out, ZIP32_LIMIT, null);
  }

  static void deflate(Path stored, Path out, long maxOffset) throws IOException {
    deflate(stored, out, maxOffset, null);
  }

  static void deflate(Path stored, Path out, long maxOffset, Observer observer) throws IOException {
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
        deflateEntries(in, ch, es, maxOffset, observer);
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

  private static void deflateEntries(
      ZipArchive.ZipIn in, FileChannel ch, List<ZipArchive.Entry> es, long maxOffset, Observer observer) throws IOException {
    int n = es.size();
    Observer.Action[] actions = new Observer.Action[n];
    int active = 0;
    for (int i = 0; i < n; i++) {
      actions[i] = observer == null ? Observer.Action.INCLUDE : observer.prepare(i, es.get(i));
      if (actions[i] != Observer.Action.SKIP) active++;
    }
    ByteArrayOutputStream cen = new ByteArrayOutputStream();
    long pos = 0;
    int count = 0;
    int newestDate = -1;
    int newestTime = 0;
    if (active > 0) {
      int threads = Math.min(active, Math.max(1, Runtime.getRuntime().availableProcessors()));
      ExecutorService pool = Executors.newFixedThreadPool(threads);
      try {
        Future<byte[]>[] packed = submitLargestFirst(pool, in, es, actions, active, observer);
        for (int i = 0; i < n; i++) {
          Observer.Action action = actions[i];
          if (action == Observer.Action.SKIP) continue;
          byte[] data = awaitResult(packed[i]);
          packed[i] = null;
          if (action == Observer.Action.INSPECT_ONLY) continue;
          ZipArchive.Entry e = es.get(i);
          if (pos >= maxOffset) {
            throw new IOException("app bundle over 4 GB: zip64 is not written here");
          }
          int dosTime = in.dosTime(e);
          int modTime = dosTime & 0xffff;
          int modDate = (dosTime >>> 16) & 0xffff;
          if (newestDate == -1 || modDate > newestDate || (modDate == newestDate && modTime > newestTime)) {
            newestDate = modDate;
            newestTime = modTime;
          }
          long len = writeEntry(ch, cen, e, dosTime, data, pos);
          pos += len;
          if (pos >= maxOffset) {
            throw new IOException("app bundle over 4 GB: zip64 is not written here");
          }
          count++;
        }
      } finally {
        pool.shutdownNow();
      }
    }
    if (observer != null) {
      if (newestDate == -1) {
        newestDate = 14881; // 2009-01-01, matching apksig ApkSigner's fallback when no entries are written
        newestTime = 0;
      }
      Result res = observer.finish(ch, cen, count, pos, newestTime, newestDate, maxOffset);
      count = res.count;
      pos = res.pos;
    }
    writeEnd(ch, cen.toByteArray(), count, pos);
  }

  @SuppressWarnings("unchecked")
  private static Future<byte[]>[] submitLargestFirst(
      ExecutorService pool, ZipArchive.ZipIn in, List<ZipArchive.Entry> es, Observer.Action[] actions, int active, Observer observer) {
    int n = es.size();
    Future<byte[]>[] packed = new Future[n];
    Integer[] order = new Integer[active];
    int k = 0;
    for (int i = 0; i < n; i++) {
      if (actions[i] != Observer.Action.SKIP) order[k++] = i;
    }
    Arrays.sort(order, (x, y) -> Long.compare(es.get(y).usize, es.get(x).usize));
    for (int i : order) {
      ZipArchive.Entry e = es.get(i);
      Observer.Action action = actions[i];
      packed[i] = pool.submit(() -> {
        if (action == Observer.Action.INSPECT_ONLY) {
          observer.inspect(i, e, in.content(e));
          return null;
        }
        if (e.method == 8) {
          byte[] raw = in.raw(e); // already deflated by bundletool (directories)
          if (observer != null) {
            if (e.usize > Integer.MAX_VALUE) {
              throw new IOException(in.path + ": entry " + e.name + " exceeds 2 GB");
            }
            observer.inspect(i, e, ZipArchive.inflate(raw, (int) e.usize));
          }
          return raw;
        }
        byte[] content = in.content(e);
        if (observer != null) observer.inspect(i, e, content);
        return ZipArchive.deflate(content, Deflater.DEFAULT_COMPRESSION);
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

    writeCen(cen, 0x0808, dosTime, e.crc, data.length, e.usize, pos, name);

    writeAll(ch, h, ByteBuffer.wrap(data), d);
    return 30L + name.length + data.length + 16L;
  }

  /** Writes a deflated entry with known header sizes and no data descriptor (matching apksig LocalFileRecord). */
  static long writeDeflatedEntry(
      FileChannel ch, ByteArrayOutputStream cen, String entryName, int dosTime, long crc, byte[] packed, long usize, long pos)
      throws IOException {
    byte[] name = entryName.getBytes(StandardCharsets.UTF_8);
    ByteBuffer h = ByteBuffer.allocate(30 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    h.putInt(0x04034b50).putShort((short) 20).putShort((short) 0x0800).putShort((short) 8).putInt(dosTime);
    h.putInt((int) crc).putInt(packed.length).putInt((int) usize).putShort((short) name.length).putShort((short) 0).put(name);
    h.flip();

    writeCen(cen, 0x0800, dosTime, crc, packed.length, usize, pos, name);

    writeAll(ch, h, ByteBuffer.wrap(packed));
    return 30L + name.length + packed.length;
  }

  private static void writeCen(
      ByteArrayOutputStream cen, int flags, int dosTime, long crc, int csize, long usize, long pos, byte[] name) throws IOException {
    ByteBuffer c = ByteBuffer.allocate(46 + name.length).order(ByteOrder.LITTLE_ENDIAN);
    c.putInt(0x02014b50).putShort((short) 20).putShort((short) 20).putShort((short) flags).putShort((short) 8).putInt(dosTime);
    c.putInt((int) crc).putInt(csize).putInt((int) usize).putShort((short) name.length);
    c.putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0).putInt(0).putInt((int) pos).put(name);
    cen.write(c.array());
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
