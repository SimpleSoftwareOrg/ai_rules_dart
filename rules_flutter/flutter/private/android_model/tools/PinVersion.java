// The app's version during the pin's Gradle run.
//
// An app made with an older Flutter template reads its version from android/local.properties itself
// (`localProperties.getProperty('flutter.versionCode')`), where `flutter build` writes the pubspec's
// version before every build; `flutter pub get` does not. For the time of the run the two version keys
// hold the markers that model.init.gradle also gives the `flutter` extension, so the pin records the
// markers and the build puts the pubspec's version in their place (`_version` of targets.bzl). The file
// gets its own bytes back afterwards: at the end of the run, in a shutdown hook when the run stops
// early (`die`, Ctrl-C), and at the start of the next run from a backup in android/.gradle when the run
// was killed and the file still holds what it wrote. A lock keeps a second pin run of the app from
// taking the markers for the user's values. A link stays a link: the bytes go to its target. Every
// write of the file is a rename of a complete copy over it, so a run killed at any point leaves the
// file with its own bytes or with the markers, never a part of either.
package rules_flutter.android;

import java.io.IOException;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class PinVersion implements AutoCloseable {
  static final String CODE_KEY = "flutter.versionCode";
  static final String NAME_KEY = "flutter.versionName";
  // The same markers as model.init.gradle's. The code is an integer: the old template calls `.toInteger()`.
  static final String CODE_MARKER = "1073741823";
  static final String NAME_MARKER = "@pubspec.version@";

  private final Path file;
  private final Path backup;
  private final Path marked;
  private final byte[] original;
  private final FileChannel lockChannel;
  private final FileLock lock;
  private final Thread hook;
  private boolean restored;

  private PinVersion(Path file, byte[] original, FileChannel lockChannel, FileLock lock) {
    this.file = file;
    this.backup = backupOf(file);
    this.marked = markedOf(file);
    this.original = original;
    this.lockChannel = lockChannel;
    this.lock = lock;
    this.hook = new Thread(this::restore, "android_pin: restore local.properties");
  }

  /** Gradle's project directory, which a stock .gitignore leaves out: a killed run leaves nothing to commit. */
  private static Path gradleDir(Path file) {
    return file.resolveSibling(".gradle");
  }

  /** Where the file's own bytes are kept during a run; one that exists at the start is from a killed run. */
  static Path backupOf(Path file) {
    return gradleDir(file).resolve("rdf_pin_local.properties.backup");
  }

  /** The SHA-256 of the bytes the run wrote into the file: a killed run's backup is put back only over those. */
  static Path markedOf(Path file) {
    return gradleDir(file).resolve("rdf_pin_local.properties.sha256");
  }

  /** Where the next bytes of the file (the target of a link) are written before they replace it. */
  static Path partialOf(Path target) {
    return target.resolveSibling("." + target.getFileName() + ".rdf_pin.tmp");
  }

  /**
   * Replaces the bytes of the file, the target when it is a link, at once: a complete copy beside it,
   * with its permissions, is renamed over it. A kill leaves the old bytes or the new ones.
   */
  static void replace(Path file, byte[] bytes) throws IOException {
    Path target = file.toRealPath();
    Path partial = partialOf(target);
    try {
      Files.write(partial, bytes);
      try {
        Files.setPosixFilePermissions(partial, Files.getPosixFilePermissions(target));
      } catch (UnsupportedOperationException e) {
        // No POSIX permissions here (Windows): the new file takes the directory's.
      }
      Files.move(partial, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
    } catch (IOException | RuntimeException e) {
      Files.deleteIfExists(partial);
      throw e;
    }
  }

  /** The lock of the pin runs of one app. */
  static Path lockOf(Path file) {
    return gradleDir(file).resolve("rdf_pin.lock");
  }

  static String sha256(byte[] bytes) {
    try {
      return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(bytes));
    } catch (java.security.NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  /** Whether the file (the target of a link) cannot be written, also for a user to whom access() says yes. */
  static boolean readOnly(Path file) {
    if (!Files.isWritable(file)) return true;
    try {
      return !Files.getPosixFilePermissions(file).contains(java.nio.file.attribute.PosixFilePermission.OWNER_WRITE);
    } catch (UnsupportedOperationException | IOException e) {
      return false;
    }
  }

  /**
   * What a killed run left: its backup is put back only when the file still holds the bytes that run
   * wrote; a file changed since (by `flutter build`, say) is the user's and stays, and the backup goes.
   */
  private static void recover(Path file) throws IOException {
    Path backup = backupOf(file);
    Path marked = markedOf(file);
    // A copy that a run killed during `replace` left; the file itself is whole.
    Files.deleteIfExists(partialOf(file.toRealPath()));
    if (Files.isRegularFile(backup)) {
      String want = Files.isRegularFile(marked) ? Files.readString(marked, StandardCharsets.US_ASCII).trim() : "";
      if (want.equals(sha256(Files.readAllBytes(file)))) {
        // A link stays a link, its target gets the bytes; the backup goes only once they are in place.
        replace(file, Files.readAllBytes(backup));
        System.err.println("android_pin: put back " + file + " from " + backup + ", which a stopped pin run left");
      } else {
        System.err.println("android_pin: " + file + " changed after a stopped pin run; kept it and removed that run's backup " + backup);
      }
    }
    Files.deleteIfExists(backup);
    Files.deleteIfExists(marked);
  }

  /**
   * Takes the lock (waiting for another pin run of the app), deals with what a killed run left, keeps
   * a backup of the file and writes the markers into it. {@link #close} puts the file back. A file that
   * cannot be written fails before anything changes.
   */
  static PinVersion open(Path file) throws IOException {
    Path lockPath = lockOf(file);
    Files.createDirectories(lockPath.getParent());
    FileChannel channel = FileChannel.open(lockPath, StandardOpenOption.CREATE, StandardOpenOption.WRITE);
    FileLock lock;
    try {
      lock = channel.tryLock();
      if (lock == null) {
        System.err.println("android_pin: waiting for the other pin run of this app (" + lockPath + ")");
        lock = channel.lock();
      }
    } catch (IOException | RuntimeException e) {
      channel.close();
      throw e;
    }
    PinVersion v = null;
    byte[] markers;
    try {
      recover(file);
      if (readOnly(file)) {
        throw new IOException(file + " is read-only. The pin writes the version markers into it for the time of its "
            + "Gradle run and then puts its bytes back; make it writable and run the pin again");
      }
      byte[] original = Files.readAllBytes(file);
      markers = withMarkers(new String(original, StandardCharsets.ISO_8859_1)).getBytes(StandardCharsets.ISO_8859_1);
      v = new PinVersion(file, original, channel, lock);
      Path partial = v.backup.resolveSibling(v.backup.getFileName() + ".tmp");
      Files.write(partial, original);
      Files.move(partial, v.backup, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      Files.writeString(v.marked, sha256(markers) + "\n", StandardCharsets.US_ASCII);
    } catch (IOException | RuntimeException e) {
      if (v != null) {
        Files.deleteIfExists(v.backup);
        Files.deleteIfExists(v.marked);
      }
      lock.release();
      channel.close();
      throw e;
    }
    Runtime.getRuntime().addShutdownHook(v.hook);
    try {
      replace(file, markers);
    } catch (IOException | RuntimeException e) {
      v.close();
      throw e;
    }
    return v;
  }

  /** Puts the file's own bytes back, removes the backup and releases the lock; once. */
  private synchronized void restore() {
    if (restored) return;
    restored = true;
    try {
      // The file first, then the hash and the backup: a kill in between leaves the file whole.
      replace(file, original);
      Files.deleteIfExists(marked);
      Files.deleteIfExists(backup);
    } catch (IOException e) {
      System.err.println("android_pin: could not put back " + file + " (" + e.getMessage() + "); its bytes are in " + backup);
    }
    try {
      lock.release();
      lockChannel.close();
    } catch (IOException e) {
      // The lock goes with the process.
    }
  }

  @Override
  public void close() {
    restore();
    try {
      Runtime.getRuntime().removeShutdownHook(hook);
    } catch (IllegalStateException e) {
      // The JVM is shutting down; the hook has run or runs.
    }
  }

  /** The key of a line of a properties file, or null for a blank or comment line. */
  static String keyOf(String line) {
    int i = 0;
    while (i < line.length() && " \t\f".indexOf(line.charAt(i)) >= 0) i++;
    if (i == line.length() || line.charAt(i) == '#' || line.charAt(i) == '!') return null;
    StringBuilder key = new StringBuilder();
    for (; i < line.length(); i++) {
      char c = line.charAt(i);
      if (c == '\\' && i + 1 < line.length()) {
        key.append(line.charAt(++i));
      } else if ("=: \t\f".indexOf(c) >= 0) {
        break;
      } else {
        key.append(c);
      }
    }
    return key.toString();
  }

  /** Whether a line continues on the next one (it ends in an odd number of backslashes). */
  private static boolean continues(String line) {
    int n = 0;
    for (int i = line.length() - 1; i >= 0 && line.charAt(i) == '\\'; i--) n++;
    return n % 2 == 1;
  }

  /**
   * The text of a properties file with both version keys set to the markers: a line that sets one is
   * replaced where it is, a missing key is appended. Every other line keeps its bytes, line ends too.
   */
  static String withMarkers(String text) {
    String eol = text.contains("\r\n") ? "\r\n" : "\n";
    StringBuilder out = new StringBuilder();
    boolean hasCode = false;
    boolean hasName = false;
    boolean continued = false;
    boolean dropping = false;
    int i = 0;
    while (i < text.length()) {
      int nl = text.indexOf('\n', i);
      int end = nl < 0 ? text.length() : nl + 1;
      String line = text.substring(i, end);
      i = end;
      String body = line.endsWith("\r\n") ? line.substring(0, line.length() - 2)
          : line.endsWith("\n") ? line.substring(0, line.length() - 1) : line;
      String ending = line.substring(body.length());
      boolean wasContinued = continued;
      continued = continues(body);
      if (wasContinued) {
        if (!dropping) out.append(line);
        continue;
      }
      String key = keyOf(body);
      dropping = CODE_KEY.equals(key) || NAME_KEY.equals(key);
      if (!dropping) {
        out.append(line);
        continue;
      }
      String value = CODE_KEY.equals(key) ? CODE_MARKER : NAME_MARKER;
      hasCode |= CODE_KEY.equals(key);
      hasName |= NAME_KEY.equals(key);
      out.append(key).append('=').append(value).append(ending.isEmpty() && continued ? eol : ending);
    }
    if (!hasCode || !hasName) {
      if (out.length() > 0 && out.charAt(out.length() - 1) != '\n') out.append(eol);
      if (!hasCode) out.append(CODE_KEY).append('=').append(CODE_MARKER).append(eol);
      if (!hasName) out.append(NAME_KEY).append('=').append(NAME_MARKER).append(eol);
    }
    return out.toString();
  }

  private static final Pattern VERSION_CODE = Pattern.compile("\"version_code\": (-?\\d+)");
  private static final Pattern QUOTED_KEY = Pattern.compile("['\"]" + Pattern.quote(CODE_KEY) + "['\"]");

  /**
   * A warning when the pin records a version code that is not the pubspec's although the app's Gradle
   * file reads `flutter.versionCode` itself (from a file of its own, say); null otherwise.
   */
  static String warning(String model, String appScript, String scriptName) {
    if (appScript == null || !QUOTED_KEY.matcher(appScript).find()) return null;
    Matcher m = VERSION_CODE.matcher(model);
    while (m.find()) {
      if (!m.group(1).equals(CODE_MARKER)) {
        return "android_pin: warning: the app's versionCode is " + m.group(1) + ", not the build number of pubspec.yaml, and "
            + scriptName + " reads '" + CODE_KEY + "' itself. To take the version from pubspec.yaml, as a stock build does, set "
            + "`versionCode = flutter.versionCode` and `versionName = flutter.versionName` in its defaultConfig, then pin again.";
      }
    }
    return null;
  }
}
