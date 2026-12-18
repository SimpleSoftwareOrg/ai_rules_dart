// Zip archive reader and raw deflate/inflate helpers. Kept apart from Apk.java, which needs AGP's
// signer and Gson, so that unit tests can exercise it on any host.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.List;
import java.util.zip.DataFormatException;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

final class ZipArchive {
  private ZipArchive() {}

  /** One entry of a zip file being read. */
  static final class Entry {
    String name;
    int method;
    long crc;
    long csize;
    long usize;
    long headerOffset;
  }

  /** Reads a zip file's central directory and gives the stored or uncompressed bytes of its entries. */
  static final class ZipIn implements Closeable {
    final Path path;
    final FileChannel ch;
    final List<Entry> entries = new ArrayList<>();

    ZipIn(Path path) throws IOException {
      this.path = path;
      ch = FileChannel.open(path, StandardOpenOption.READ);
      try {
        long size = ch.size();
        int tail = (int) Math.min(size, 65557);
        ByteBuffer t = read(size - tail, tail);
        int eocd = -1;
        for (int i = tail - 22; i >= 0; i--) {
          if (t.getInt(i) == 0x06054b50) {
            eocd = i;
            break;
          }
        }
        if (eocd < 0) throw new IOException(path + " is not a zip file");
        int disk = t.getShort(eocd + 4) & 0xffff;
        int cdDisk = t.getShort(eocd + 6) & 0xffff;
        int diskCount = t.getShort(eocd + 8) & 0xffff;
        int count = t.getShort(eocd + 10) & 0xffff;
        long cdSize = t.getInt(eocd + 12) & 0xffffffffL;
        long cdOffset = t.getInt(eocd + 16) & 0xffffffffL;
        if (count == 0xffff || diskCount == 0xffff || cdOffset == 0xffffffffL || cdSize == 0xffffffffL) {
          throw new IOException(path + ": zip64 archives are not supported");
        }
        if (disk != 0 || cdDisk != 0 || diskCount != count) {
          throw new IOException(path + ": multi-disk zip archives are not supported");
        }
        if (cdSize > Integer.MAX_VALUE) {
          throw new IOException(path + ": central directory exceeds 2 GB");
        }
        ByteBuffer cd = read(cdOffset, (int) cdSize);
        int p = 0;
        for (int i = 0; i < count; i++) {
          if (p + 46 > cd.limit() || cd.getInt(p) != 0x02014b50) {
            throw new IOException(path + ": bad central directory");
          }
          Entry e = new Entry();
          e.method = cd.getShort(p + 10) & 0xffff;
          e.crc = cd.getInt(p + 16) & 0xffffffffL;
          e.csize = cd.getInt(p + 20) & 0xffffffffL;
          e.usize = cd.getInt(p + 24) & 0xffffffffL;
          int n = cd.getShort(p + 28) & 0xffff;
          int m = cd.getShort(p + 30) & 0xffff;
          int k = cd.getShort(p + 32) & 0xffff;
          e.headerOffset = cd.getInt(p + 42) & 0xffffffffL;
          if (e.csize == 0xffffffffL || e.usize == 0xffffffffL || e.headerOffset == 0xffffffffL) {
            throw new IOException(path + ": zip64 archives are not supported");
          }
          if (p + 46 + n + m + k > cd.limit()) {
            throw new IOException(path + ": bad central directory");
          }
          byte[] name = new byte[n];
          cd.position(p + 46);
          cd.get(name);
          e.name = new String(name, StandardCharsets.UTF_8);
          entries.add(e);
          p += 46 + n + m + k;
        }
      } catch (Throwable t) {
        try {
          ch.close();
        } catch (IOException suppressed) {
          t.addSuppressed(suppressed);
        }
        throw t;
      }
    }

    private ByteBuffer read(long offset, int length) throws IOException {
      ByteBuffer b = ByteBuffer.allocate(length).order(ByteOrder.LITTLE_ENDIAN);
      while (b.hasRemaining()) {
        int r = ch.read(b, offset + b.position());
        if (r < 0) throw new IOException(path + ": truncated");
      }
      b.flip();
      return b;
    }

    long dataOffset(Entry e) throws IOException {
      ByteBuffer h = read(e.headerOffset, 30);
      if (h.getInt(0) != 0x04034b50) {
        throw new IOException(path + ": bad local file header for " + e.name);
      }
      return e.headerOffset + 30 + (h.getShort(26) & 0xffff) + (h.getShort(28) & 0xffff);
    }

    /** The entry's bytes as stored in the archive. */
    byte[] raw(Entry e) throws IOException {
      if (e.csize > Integer.MAX_VALUE) {
        throw new IOException(path + ": entry " + e.name + " exceeds 2 GB");
      }
      return read(dataOffset(e), (int) e.csize).array();
    }

    /** The MS-DOS time and date of the entry's local header. */
    int dosTime(Entry e) throws IOException {
      return read(e.headerOffset + 10, 4).getInt(0);
    }

    /** The entry's content, uncompressed. */
    byte[] content(Entry e) throws IOException {
      if (e.csize > Integer.MAX_VALUE || e.usize > Integer.MAX_VALUE) {
        throw new IOException(path + ": entry " + e.name + " exceeds 2 GB");
      }
      byte[] raw = read(dataOffset(e), (int) e.csize).array();
      if (e.method == 0) {
        if (e.csize != e.usize) throw new IOException(path + ": corrupt stored entry " + e.name);
        return raw;
      }
      if (e.method == 8) return inflate(raw, (int) e.usize);
      throw new IOException(path + ": unsupported compression method " + e.method + " for " + e.name);
    }

    @Override
    public void close() throws IOException {
      ch.close();
    }
  }

  static byte[] deflate(byte[] data, int level) {
    Deflater d = new Deflater(level, true);
    try {
      d.setInput(data);
      d.finish();
      ByteArrayOutputStream out = new ByteArrayOutputStream(Math.max(64, data.length / 2));
      byte[] buf = new byte[1 << 16];
      while (!d.finished()) out.write(buf, 0, d.deflate(buf));
      return out.toByteArray();
    } finally {
      d.end();
    }
  }

  static byte[] inflate(byte[] raw, int size) throws IOException {
    Inflater i = new Inflater(true);
    try {
      i.setInput(raw);
      byte[] out = new byte[size];
      int n = 0;
      while (n < size) {
        int r = i.inflate(out, n, size - n);
        if (r == 0 && (i.finished() || i.needsInput())) break;
        n += r;
      }
      if (n != size) throw new IOException("bad deflate stream");
      return out;
    } catch (DataFormatException e) {
      throw new IOException(e);
    } finally {
      i.end();
    }
  }
}
