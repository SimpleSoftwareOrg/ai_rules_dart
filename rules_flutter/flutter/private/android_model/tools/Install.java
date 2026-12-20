// `bazel run //:app_install` (debug splits, profile, or release): builds and installs the app and
// starts it on the device.
//
// In debug mode, only what changed is sent. The device keeps a small list of what it has (split name
// and sha256, in /data/local/tmp); a split whose hash is the same is left alone, so after a Dart edit
// only the `dart` split travels and after a Kotlin edit only that project's split. The first install,
// a changed set of splits, or a device that lost the app, installs everything.
//
// The hash of a split is the expensive part (the base split of a large app is 128 MB). The state file
// therefore also remembers (in a second file next to the state, so that an older tool still reads the
// state) per split, the digest together with what the file system says about the file (real path, size,
// mtime, ctime, inode, device). A split is not hashed again when all of that is unchanged and the entry
// was taken from a file that had been quiet for two seconds (the clock of the file system is coarse).
//
// For a release or profile app whose signing configuration is external, `--needs-sign` signs the
// selected APK into a temporary directory using the user's key (`ANDROID_KEYSTORE_*`,
// `android/key.properties`, `--key-properties`, or `--debug-key`) and deletes the temporary directory
// when finished. `--from-bundle` invokes bundletool (`build-apks --connected-device` and
// `install-apks`) with the same key via temporary owner-only password files deleted afterwards so no
// password appears on any child process command line.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermission;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Properties;
import java.util.Set;
import java.util.HexFormat;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.stream.Stream;

public final class Install {
  /** An error the user is told about; `main` prints it and exits 1. */
  static final class Fail extends RuntimeException {
    Fail(String message) {
      super(message);
    }
  }

  /** Resolved keystore and signing credentials; passwords are never printed or passed on argv. */
  static final class SigningKey {
    final Path store;
    final String storePassword;
    final String keyAlias;
    final String keyPassword;
    final String source;
    final PrivateKey privateKey;
    final List<X509Certificate> certificates;

    SigningKey(
        Path store,
        String storePassword,
        String keyAlias,
        String keyPassword,
        String source,
        PrivateKey privateKey,
        List<X509Certificate> certificates) {
      this.store = store;
      this.storePassword = storePassword;
      this.keyAlias = keyAlias;
      this.keyPassword = keyPassword;
      this.source = source;
      this.privateKey = privateKey;
      this.certificates = certificates;
    }
  }

  /** Signs an unsigned APK into `signedOut` (implemented with AGP's apksig in `ReleaseInstall`). */
  @FunctionalInterface
  interface ApkSignerFn {
    void sign(
        SigningKey key,
        Path unsignedApk,
        Path signedApk,
        int minSdk,
        Boolean v1,
        Boolean v2,
        Boolean v3)
        throws Exception;
  }

  /** Runs bundletool with args and extra env vars, returning output. */
  @FunctionalInterface
  interface BundleToolFn {
    String run(List<String> args, Map<String, String> extraEnv) throws Exception;
  }

  /** How long a file must have been quiet before its digest may be remembered (a test shortens it). */
  static long quietNanos = 2_000_000_000L;

  private static final String SEP = "@@rdf-install-state@@";

  /** What the file system says about a file; two equal values mean the same bytes unless the file is racy. */
  static final class Stat {
    final String path;
    final long size;
    final long mtimeNs;
    final long ctimeNs;
    final String key;

    Stat(String path, long size, long mtimeNs, long ctimeNs, String key) {
      this.path = path;
      this.size = size;
      this.mtimeNs = mtimeNs;
      this.ctimeNs = ctimeNs;
      this.key = key;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Stat && line().equals(((Stat) o).line());
    }

    @Override
    public int hashCode() {
      return line().hashCode();
    }

    /** The stat of `p`, or null when this platform cannot say enough (then the file is always hashed). */
    static Stat of(Path p) throws IOException {
      try {
        Path real = p.toRealPath();
        Object fileKey = Files.readAttributes(real, java.nio.file.attribute.BasicFileAttributes.class).fileKey();
        Object ino = Files.getAttribute(real, "unix:ino");
        Object dev = Files.getAttribute(real, "unix:dev");
        FileTime ctime = (FileTime) Files.getAttribute(real, "unix:ctime");
        FileTime mtime = Files.getLastModifiedTime(real);
        String path = real.toString();
        if (fileKey == null || path.indexOf('\n') >= 0 || path.indexOf('\r') >= 0) return null;
        return new Stat(path, Files.size(real), nanos(mtime), nanos(ctime), dev + ":" + ino);
      } catch (UnsupportedOperationException | IllegalArgumentException e) {
        return null;
      }
    }

    private static long nanos(FileTime t) {
      java.time.Instant i = t.toInstant();
      return i.getEpochSecond() * 1_000_000_000L + i.getNano();
    }

    /** Whether a digest taken from this stat, `now` being the wall clock (ns) of the stat, may be remembered. */
    boolean quiet(long nowNs) {
      return nowNs - Math.max(mtimeNs, ctimeNs) > quietNanos;
    }

    String line() {
      return size + " " + mtimeNs + " " + ctimeNs + " " + key + " " + path;
    }

    static Stat parse(String text) {
      String[] f = text.split(" ", 5);
      if (f.length != 5) return null;
      try {
        return new Stat(f[4], Long.parseLong(f[0]), Long.parseLong(f[1]), Long.parseLong(f[2]), f[3]);
      } catch (NumberFormatException e) {
        return null;
      }
    }
  }

  /** The digest of a host file, with the stat it was taken from. */
  static final class Remembered {
    final String sha;
    final Stat stat;

    Remembered(String sha, Stat stat) {
      this.sha = sha;
      this.stat = stat;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Remembered && sha.equals(((Remembered) o).sha) && stat.equals(((Remembered) o).stat);
    }

    @Override
    public int hashCode() {
      return sha.hashCode() ^ stat.hashCode();
    }
  }

  /** The state file's text: one `name sha` line per installed split. */
  static String render(Map<String, String> now) {
    StringBuilder sb = new StringBuilder();
    for (Map.Entry<String, String> s : now.entrySet()) sb.append(s.getKey()).append(' ').append(s.getValue()).append('\n');
    return sb.toString();
  }

  /** The remembered-files file's text: `name sha size mtime ctime key path` per split. */
  static String renderFiles(Map<String, Remembered> files) {
    StringBuilder sb = new StringBuilder();
    for (Map.Entry<String, Remembered> s : files.entrySet()) {
      sb.append(s.getKey()).append(' ').append(s.getValue().sha).append(' ').append(s.getValue().stat.line()).append('\n');
    }
    return sb.toString();
  }

  static Map<String, String> parseInstalled(String text) {
    Map<String, String> installed = new LinkedHashMap<>();
    for (String line : text.split("\\R")) {
      String[] kv = line.trim().split(" ", 2);
      if (kv.length == 2) installed.put(kv[0], kv[1]);
    }
    return installed;
  }

  static Map<String, Remembered> parseFiles(String text) {
    Map<String, Remembered> files = new LinkedHashMap<>();
    for (String line : text.split("\\R")) {
      String[] f = line.split(" ", 3);
      Stat st = f.length == 3 ? Stat.parse(f[2]) : null;
      if (st != null) files.put(f[0], new Remembered(f[1], st));
    }
    return files;
  }

  /** The sha256 of `p`; stops with null as soon as `cancel` is set. */
  static String sha256(Path p, AtomicBoolean cancel) throws IOException {
    MessageDigest md;
    try {
      md = MessageDigest.getInstance("SHA-256");
    } catch (java.security.NoSuchAlgorithmException e) {
      throw new Fail("this JVM has no SHA-256: " + e.getMessage());
    }
    try (InputStream in = Files.newInputStream(p)) {
      byte[] buf = new byte[1 << 20];
      for (int n; (n = in.read(buf)) > 0;) {
        if (cancel.get()) return null;
        md.update(buf, 0, n);
      }
    }
    return HexFormat.of().formatHex(md.digest());
  }

  /** One split's digest: from the remembered one when the file is as it was, else from hashing. */
  private static final class Digest {
    final Path path;
    final Stat before;
    final long statNs;
    final AtomicBoolean cancel = new AtomicBoolean();
    final CompletableFuture<String> hash;
    boolean hashed;

    Digest(Path path) throws IOException {
      this.path = path;
      this.statNs = nowNs();
      this.before = Stat.of(path);
      this.hash = CompletableFuture.supplyAsync(() -> {
        try {
          return sha256(path, cancel);
        } catch (IOException e) {
          throw new java.io.UncheckedIOException("cannot read " + path, e);
        }
      }, r -> {
        Thread t = new Thread(r, "rdf-install-hash");
        t.setDaemon(true);
        t.start();
      });
    }

    String get(Remembered known) throws IOException {
      if (known != null && before != null && known.stat.equals(before) && known.stat.quiet(statNs)) {
        cancel.set(true);
        return known.sha;
      }
      hashed = true;
      try {
        return hash.get();
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        throw new Fail("interrupted while hashing " + path);
      } catch (ExecutionException e) {
        if (e.getCause() instanceof Fail) throw (Fail) e.getCause();
        throw new Fail("cannot read " + path + ": " + e.getCause().getMessage());
      }
    }

    /** What to remember about this file after `sha` was found: nothing unless the file held still and was quiet. */
    Remembered remember(String sha) throws IOException {
      if (before == null || !before.quiet(statNs)) return null;
      return before.equals(Stat.of(path)) ? new Remembered(sha, before) : null;
    }
  }

  static long nowNs() {
    java.time.Instant i = java.time.Instant.now();
    return i.getEpochSecond() * 1_000_000_000L + i.getNano();
  }

  static Path resolveRunfile(String rlocation, Map<String, String> env) {
    Path direct = Paths.get(rlocation);
    if (Files.isRegularFile(direct)) return direct;
    for (String envVar : List.of("RUNFILES_DIR", "TEST_SRCDIR")) {
      String root = env.get(envVar);
      if (root != null && !root.isEmpty()) {
        Path candidate = Paths.get(root, "_main").resolve(rlocation).normalize();
        if (Files.isRegularFile(candidate)) return candidate;
      }
    }
    return null;
  }

  static void deleteTree(Path root) {
    if (root == null || !Files.exists(root)) return;
    try (Stream<Path> walk = Files.walk(root)) {
      for (Path p : walk.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(p);
      }
    } catch (IOException ignored) {
      // Best-effort cleanup of temp artifacts.
    }
  }

  static SigningKey loadKeyStore(Path store, String storePassword, String keyAlias, String keyPassword, String source) {
    if (!Files.isRegularFile(store)) {
      throw new Fail("the key store " + store + " (from " + source + ") does not exist");
    }
    try {
      KeyStore ks = KeyStore.getInstance(store.toFile(), storePassword.toCharArray());
      PrivateKey pk = (PrivateKey) ks.getKey(keyAlias, keyPassword.toCharArray());
      if (pk == null) throw new Fail("the key store " + store + " has no key `" + keyAlias + "`");
      List<X509Certificate> certs = new ArrayList<>();
      for (Certificate c : ks.getCertificateChain(keyAlias)) certs.add((X509Certificate) c);
      return new SigningKey(store, storePassword, keyAlias, keyPassword, source, pk, certs);
    } catch (Fail f) {
      throw f;
    } catch (IOException | java.security.GeneralSecurityException e) {
      // The cause can quote what was typed; say only what failed.
      throw new Fail("cannot open the key store " + store + " or its key `" + keyAlias + "` with the passwords from " + source);
    }
  }

  static SigningKey resolveKey(
      Path cwd,
      Path appDir,
      Map<String, String> env,
      String keyProperties,
      String config,
      boolean allowDebugKeyHint) {
    String storeFile = env.get("ANDROID_KEYSTORE_FILE");
    String storePassword = env.get("ANDROID_KEYSTORE_PASSWORD");
    String keyAlias = env.get("ANDROID_KEY_ALIAS");
    String keyPassword = env.get("ANDROID_KEY_PASSWORD");
    Path storeBase = cwd;
    String source = "the environment";
    if (storeFile == null) {
      Path file = keyProperties != null ? cwd.resolve(keyProperties) : appDir.resolve("android").resolve("key.properties");
      if (!Files.isRegularFile(file)) {
        String extraHint = allowDebugKeyHint ? ", or pass --debug-key for a quick local test with the debug key" : "";
        throw new Fail("no key to sign the `" + config + "` signing configuration's build with. Set ANDROID_KEYSTORE_FILE, ANDROID_KEYSTORE_PASSWORD, "
            + "ANDROID_KEY_ALIAS and ANDROID_KEY_PASSWORD, or write " + appDir.resolve("android").resolve("key.properties")
            + " (storeFile, storePassword, keyAlias, keyPassword; keep it out of version control), or name such a file with --key-properties"
            + extraHint + ".");
      }
      Properties p = new Properties();
      try (InputStream in = Files.newInputStream(file)) {
        p.load(in);
      } catch (IOException e) {
        throw new Fail("cannot read " + file + ": " + e.getMessage());
      }
      storeFile = p.getProperty("storeFile");
      storePassword = p.getProperty("storePassword");
      keyAlias = p.getProperty("keyAlias");
      keyPassword = p.getProperty("keyPassword");
      // As the app's Gradle file reads it: `file(...)` in android/app.
      storeBase = keyProperties != null ? file.toAbsolutePath().getParent() : appDir.resolve("android").resolve("app");
      source = file.toString();
    }
    if (storeFile == null || storePassword == null || keyAlias == null) {
      throw new Fail(source + " does not give the key store, its password and the key alias (storeFile, storePassword, keyAlias; "
          + "ANDROID_KEYSTORE_FILE, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS)");
    }
    if (keyPassword == null) keyPassword = storePassword;
    Path store = storeBase.resolve(storeFile).normalize();
    return loadKeyStore(store, storePassword, keyAlias, keyPassword, source);
  }

  private static Path writePasswordFile(Path dir, String name, String password) throws IOException {
    Path file = dir.resolve(name);
    Files.writeString(file, password, StandardCharsets.UTF_8);
    try {
      Files.setPosixFilePermissions(
          file,
          Set.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE));
    } catch (UnsupportedOperationException ignored) {
      // Non-POSIX filesystem (for example Windows): restrict access on a best-effort basis.
      file.toFile().setReadable(false, false);
      file.toFile().setReadable(true, true);
      file.toFile().setWritable(false, false);
      file.toFile().setWritable(true, true);
    }
    return file;
  }

  private final ApkSignerFn apkSigner;
  private final BundleToolFn bundleTool;
  private final List<String> adb = new ArrayList<>();
  private String serial;

  Install() {
    this(
        (key, in, out, minSdk, v1, v2, v3) -> {
          throw new Fail("APK signing requires release install dependencies");
        },
        null);
  }

  Install(ApkSignerFn apkSigner, BundleToolFn bundleTool) {
    this.apkSigner = apkSigner;
    this.bundleTool = bundleTool;
  }

  private void checkDeviceError(String text, String pkg) {
    String lower = text.toLowerCase(Locale.ROOT);
    if (lower.contains("device unauthorized") || lower.contains("device is unauthorized")) {
      throw new Fail("device is unauthorized for adb debugging; unlock the device and accept the USB debugging prompt, then run again"
          + (serial != null ? " (device: " + serial + ")" : ""));
    }
    if (text.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") && pkg != null) {
      throw new Fail(text.stripTrailing() + "\n\n" + pkg + " is installed on the device with another signing key (for example a build of"
          + " `flutter run`, or one signed before this app's debug key changed). Android updates an app only with the key it was"
          + " installed with. Uninstall it once, which deletes its data, and run again:\n  "
          + String.join(" ", adb) + " uninstall " + pkg);
    }
  }

  /** Runs adb; returns its output, or null when it failed and `must` is false. */
  private String run(boolean must, String pkg, String... args) throws Exception {
    List<String> cmd = new ArrayList<>(adb);
    cmd.addAll(List.of(args));
    Process p = new ProcessBuilder(cmd).redirectErrorStream(true).start();
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    p.getInputStream().transferTo(out);
    int rc = p.waitFor();
    String text = out.toString(StandardCharsets.UTF_8);
    if (rc != 0) {
      checkDeviceError(text, pkg);
      if (must) throw new Fail(String.join(" ", cmd) + " failed:\n" + text);
      return null;
    }
    return text;
  }

  private static String runCommandWithEnv(List<String> cmd, Map<String, String> extraEnv) throws Exception {
    ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true);
    if (extraEnv != null) pb.environment().putAll(extraEnv);
    Process p = pb.start();
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    p.getInputStream().transferTo(out);
    int rc = p.waitFor();
    String text = out.toString(StandardCharsets.UTF_8);
    if (rc != 0) {
      throw new Fail(String.join(" ", cmd) + " failed:\n" + text);
    }
    return text;
  }

  static String quote(String s) {
    return "'" + s.replace("'", "'\\''") + "'";
  }

  /** One adb call: the installed digests (empty when the app is gone) and the remembered files. */
  private Map<String, Remembered> readDevice(String pkg, String state, String fpFile, Map<String, String> installedOut) throws Exception {
    String out = run(false, pkg, "shell", "pm path " + quote(pkg) + "; echo " + SEP + "; cat " + quote(state) + " 2>/dev/null; echo " + SEP + "; cat " + quote(fpFile) + " 2>/dev/null; true");
    if (out == null) return new LinkedHashMap<>();
    String[] part = out.split(SEP, -1);
    if (part.length != 3) return new LinkedHashMap<>();
    if (part[0].contains("package:")) installedOut.putAll(parseInstalled(part[1]));
    return parseFiles(part[2]);
  }

  public static void main(String[] args) throws Exception {
    try {
      new Install().execute(args, System.getenv(), System.out);
    } catch (Fail f) {
      System.err.println("install: " + f.getMessage());
      System.exit(1);
    }
  }

  /** Selects the first ABI from `ro.product.cpu.abilist` present in `abiApks`. */
  private Map.Entry<String, Path> selectAbiApk(String pkg, Map<String, Path> abiApks) throws Exception {
    String raw = run(true, pkg, "shell", "getprop ro.product.cpu.abilist");
    String abilist = raw == null ? "" : raw.trim();
    if (abilist.isEmpty()) {
      String fallback = run(false, pkg, "shell", "getprop ro.product.cpu.abi");
      abilist = fallback == null ? "" : fallback.trim();
    }
    for (String entry : abilist.split(",")) {
      String abi = entry.trim();
      if (!abi.isEmpty() && abiApks.containsKey(abi)) {
        return Map.entry(abi, abiApks.get(abi));
      }
    }
    throw new Fail("device ABIs (" + (abilist.isEmpty() ? "<empty>" : abilist)
        + ") match none of the split_per_abi APKs (" + String.join(", ", abiApks.keySet()) + ")");
  }

  private SigningKey resolveDebugKey(
      Map<String, String> env,
      String debugKeystoreArg,
      String debugAlias,
      String debugStorePass,
      String debugKeyPass,
      Path tmpDir) throws IOException {
    Path store = null;
    if (debugKeystoreArg != null) {
      store = resolveRunfile(debugKeystoreArg, env);
      if (store == null) store = Paths.get(debugKeystoreArg);
    } else {
      store = resolveRunfile("flutter/private/android_model/debug.keystore", env);
    }
    if ((store == null || !Files.isRegularFile(store)) && tmpDir != null) {
      try (InputStream in = Install.class.getClassLoader().getResourceAsStream("flutter/private/android_model/debug.keystore")) {
        if (in != null) {
          Path extracted = tmpDir.resolve("debug.keystore");
          Files.write(extracted, in.readAllBytes());
          store = extracted;
        }
      }
    }
    if (store == null) {
      throw new Fail("no debug keystore found for --debug-key");
    }
    return loadKeyStore(store, debugStorePass, debugAlias, debugKeyPass, "--debug-key");
  }

  private void installSplits(
      String pkg,
      Map<String, Path> splits,
      boolean launch,
      PrintStream log) throws Exception {
    long tHash = System.nanoTime();
    Map<String, Digest> digests = new LinkedHashMap<>();
    for (Map.Entry<String, Path> s : splits.entrySet()) digests.put(s.getKey(), new Digest(s.getValue()));
    String stateFile = "/data/local/tmp/rdf-install-" + pkg + ".txt";
    String fpFile = stateFile.replace(".txt", ".fp");
    Map<String, String> had = new LinkedHashMap<>();
    Map<String, Remembered> remembered = readDevice(pkg, stateFile, fpFile, had);

    Map<String, String> now = new LinkedHashMap<>();
    Map<String, Remembered> files = new LinkedHashMap<>();
    int hashedCount = 0;
    for (Map.Entry<String, Digest> d : digests.entrySet()) {
      Remembered known = remembered.get(d.getKey());
      String sha = d.getValue().get(known);
      now.put(d.getKey(), sha);
      if (d.getValue().hashed) hashedCount++;
      Remembered r = d.getValue().remember(sha);
      if (r != null) files.put(d.getKey(), r);
    }
    double hashSecs = (System.nanoTime() - tHash) / 1e9;
    List<String> changed = new ArrayList<>();
    for (Map.Entry<String, String> s : now.entrySet()) {
      if (!s.getValue().equals(had.get(s.getKey()))) changed.add(s.getKey());
    }
    long t0 = System.nanoTime();
    boolean all = had.isEmpty() || !had.keySet().equals(now.keySet()) || changed.contains("base");
    boolean writeFiles = !files.equals(remembered);
    if (changed.isEmpty()) {
      log.printf("install: %s is up to date on the device (%d of %d splits hashed, %.2f s)%n", pkg, hashedCount, now.size(), hashSecs);
    } else {
      List<String> cmd = new ArrayList<>(List.of("install-multiple", "-r", "-t", "-d"));
      if (!all) cmd.addAll(List.of("-p", pkg));
      for (String name : all ? new ArrayList<>(now.keySet()) : changed) cmd.add(splits.get(name).toString());
      run(true, pkg, cmd.toArray(new String[0]));
    }
    // One adb call writes the state (only after the install succeeded) and starts the app.
    StringBuilder sh = new StringBuilder();
    if (!changed.isEmpty()) sh.append("printf %s ").append(quote(render(now))).append(" > ").append(quote(stateFile)).append("; ");
    if (writeFiles) sh.append("printf %s ").append(quote(renderFiles(files))).append(" > ").append(quote(fpFile)).append("; ");
    if (launch) {
      sh.append("am force-stop ").append(quote(pkg)).append("; monkey -p ").append(quote(pkg)).append(" -c android.intent.category.LAUNCHER 1");
    }
    if (sh.length() > 0) run(true, pkg, "shell", sh.toString());
    if (!changed.isEmpty()) {
      log.printf("install: %s: %s in %.2f s (%d of %d splits hashed, %.2f s)%n", pkg, all ? "all " + now.size() + " splits" : String.join(", ", changed), (System.nanoTime() - t0) / 1e9, hashedCount, now.size(), hashSecs);
    }
  }

  /** Resolves an executable `adb` from `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or `PATH`, else null. */
  static Path resolveAdb(Map<String, String> env) {
    String binName = System.getProperty("os.name").toLowerCase(Locale.ROOT).contains("windows") ? "adb.exe" : "adb";
    String home = env.get("ANDROID_HOME");
    if (home == null || home.isEmpty()) home = env.get("ANDROID_SDK_ROOT");
    if (home != null && !home.isEmpty()) {
      Path sdkAdb = Paths.get(home, "platform-tools", binName);
      if (Files.isRegularFile(sdkAdb) && Files.isExecutable(sdkAdb)) {
        return sdkAdb.toAbsolutePath();
      }
    }
    String pathEnv = env.get("PATH");
    if (pathEnv != null && !pathEnv.isEmpty()) {
      for (String entry : pathEnv.split(java.util.regex.Pattern.quote(java.io.File.pathSeparator))) {
        if (entry.isEmpty()) continue;
        Path cand = Paths.get(entry, binName);
        if (Files.isRegularFile(cand) && Files.isExecutable(cand)) {
          return cand.toAbsolutePath();
        }
      }
    }
    return null;
  }

  private static String nextArg(String[] args, int index, String flag) {
    if (index >= args.length) {
      throw new Fail(flag + " requires an argument");
    }
    return args[index];
  }

  void execute(String[] args, Map<String, String> env, PrintStream log) throws Exception {
    String pkg = null;
    String app = ".";
    String config = "release";
    int minSdk = 24;
    Boolean v1 = null;
    Boolean v2 = null;
    Boolean v3 = null;
    boolean needsSign = false;
    boolean useDebugKey = false;
    boolean fromBundle = false;
    boolean launch = true;
    String keyProperties = null;
    String bundlePathArg = null;
    String debugKeystoreArg = null;
    String debugAlias = "androiddebugkey";
    String debugStorePass = "android";
    String debugKeyPass = "android";
    Map<String, Path> splits = new LinkedHashMap<>();
    Map<String, Path> abiApks = new LinkedHashMap<>();
    serial = env.get("ANDROID_SERIAL");

    List<String> allArgs = new ArrayList<>();
    String fixedFile = System.getProperty("rules_flutter.install_file");
    if (fixedFile != null && !fixedFile.isEmpty()) {
      Path argsPath = resolveRunfile(fixedFile, env);
      if (argsPath == null) throw new Fail("missing install args file `" + fixedFile + "` in runfiles");
      for (String line : Files.readAllLines(argsPath, StandardCharsets.UTF_8)) {
        if (!line.isEmpty()) allArgs.add(line);
      }
    }
    allArgs.addAll(List.of(args));
    args = allArgs.toArray(new String[0]);

    for (int i = 0; i < args.length; i++) {
      String flag = args[i];
      switch (flag) {
        case "--package": pkg = nextArg(args, ++i, flag); break;
        case "--app": app = nextArg(args, ++i, flag); break;
        case "--config": config = nextArg(args, ++i, flag); break;
        case "--min-sdk": minSdk = Integer.parseInt(nextArg(args, ++i, flag)); break;
        case "--v1": v1 = Boolean.parseBoolean(nextArg(args, ++i, flag)); break;
        case "--v2": v2 = Boolean.parseBoolean(nextArg(args, ++i, flag)); break;
        case "--v3": v3 = Boolean.parseBoolean(nextArg(args, ++i, flag)); break;
        case "--needs-sign": needsSign = true; break;
        case "--debug-key": useDebugKey = true; break;
        case "--from-bundle": fromBundle = true; break;
        case "--key-properties": keyProperties = nextArg(args, ++i, flag); break;
        case "--bundle": bundlePathArg = nextArg(args, ++i, flag); break;
        case "--debug-keystore": debugKeystoreArg = nextArg(args, ++i, flag); break;
        case "--debug-alias": debugAlias = nextArg(args, ++i, flag); break;
        case "--debug-store-pass": debugStorePass = nextArg(args, ++i, flag); break;
        case "--debug-key-pass": debugKeyPass = nextArg(args, ++i, flag); break;
        case "--split": {
          String[] kv = nextArg(args, ++i, flag).split("=", 2);
          if (kv.length != 2) throw new Fail(flag + " expects name=path");
          splits.put(kv[0], Paths.get(kv[1]));
          break;
        }
        case "--abi-apk": {
          String[] kv = nextArg(args, ++i, flag).split("=", 2);
          if (kv.length != 2) throw new Fail(flag + " expects abi=path");
          abiApks.put(kv[0], Paths.get(kv[1]));
          break;
        }
        case "-s": case "--device": serial = nextArg(args, ++i, flag); break;
        case "--no-launch": launch = false; break;
        default: throw new Fail("unknown argument " + flag + " (known: -s <device>, --no-launch, --debug-key, --key-properties <file>, --from-bundle)");
      }
    }
    if (pkg == null) throw new Fail("no --package");

    Path resolvedAdb = resolveAdb(env);
    String adbExe = resolvedAdb != null ? resolvedAdb.toString() : "adb";
    adb.clear();
    adb.add(adbExe);
    if (serial != null) adb.addAll(List.of("-s", serial));

    String wsEnv = env.get("BUILD_WORKSPACE_DIRECTORY");
    Path ws = wsEnv != null ? Paths.get(wsEnv) : Paths.get("").toAbsolutePath();
    Path cwd = env.get("BUILD_WORKING_DIRECTORY") != null ? Paths.get(env.get("BUILD_WORKING_DIRECTORY")) : ws;
    Path appDir = ws.resolve(app).normalize();

    if (fromBundle) {
      if (bundlePathArg == null) throw new Fail("--from-bundle requires an app bundle");
      Path bundlePath = Paths.get(bundlePathArg);
      Path tmpDir = Files.createTempDirectory("rdf-install-");
      Thread hook = new Thread(() -> deleteTree(tmpDir), "rdf-install-cleanup");
      Runtime.getRuntime().addShutdownHook(hook);
      try {
        SigningKey key;
        if (useDebugKey) {
          key = resolveDebugKey(env, debugKeystoreArg, debugAlias, debugStorePass, debugKeyPass, tmpDir);
        } else if (needsSign || keyProperties != null) {
          key = resolveKey(cwd, appDir, env, keyProperties, config, true);
        } else {
          key = resolveDebugKey(env, debugKeystoreArg, debugAlias, debugStorePass, debugKeyPass, tmpDir);
        }
        BundleToolFn runner = bundleTool != null ? bundleTool : (btArgs, btEnv) -> {
          String bin = env.get("RDF_BUNDLETOOL_BIN");
          if (bin == null || bin.isEmpty()) {
            throw new Fail("--from-bundle requires bundletool");
          }
          List<String> cmd = new ArrayList<>();
          cmd.add(bin);
          cmd.addAll(btArgs);
          return runCommandWithEnv(cmd, btEnv);
        };
        Path apksOut = tmpDir.resolve("app.apks");
        List<String> buildCmd = new ArrayList<>(List.of(
            "build-apks",
            "--bundle=" + bundlePath.toAbsolutePath(),
            "--output=" + apksOut.toAbsolutePath(),
            "--connected-device"));
        if (resolvedAdb != null) buildCmd.add("--adb=" + resolvedAdb);
        if (serial != null) buildCmd.add("--device-id=" + serial);
        Path ksPassFile = writePasswordFile(tmpDir, "ks.pass", key.storePassword);
        Path keyPassFile = writePasswordFile(tmpDir, "key.pass", key.keyPassword);
        buildCmd.addAll(List.of(
            "--ks=" + key.store.toAbsolutePath(),
            "--ks-pass=file:" + ksPassFile.toAbsolutePath(),
            "--ks-key-alias=" + key.keyAlias,
            "--key-pass=file:" + keyPassFile.toAbsolutePath()));
        long t0 = System.nanoTime();
        try {
          runner.run(buildCmd, Map.of());
        } catch (Fail f) {
          checkDeviceError(f.getMessage(), pkg);
          throw f;
        }
        List<String> installCmd = new ArrayList<>(List.of(
            "install-apks",
            "--apks=" + apksOut.toAbsolutePath(),
            "--allow-downgrade"));
        if (resolvedAdb != null) installCmd.add("--adb=" + resolvedAdb);
        if (serial != null) installCmd.add("--device-id=" + serial);
        try {
          runner.run(installCmd, Map.of());
        } catch (Fail f) {
          checkDeviceError(f.getMessage(), pkg);
          throw f;
        }
        String stateFile = "/data/local/tmp/rdf-install-" + pkg + ".txt";
        String fpFile = stateFile.replace(".txt", ".fp");
        StringBuilder sh = new StringBuilder("rm -f ").append(quote(stateFile)).append(' ').append(quote(fpFile));
        if (launch) {
          sh.append("; am force-stop ").append(quote(pkg)).append("; monkey -p ").append(quote(pkg)).append(" -c android.intent.category.LAUNCHER 1");
        }
        run(true, pkg, "shell", sh.toString());
        log.printf("install: %s: installed from bundle in %.2f s%n", pkg, (System.nanoTime() - t0) / 1e9);
      } finally {
        deleteTree(tmpDir);
        try {
          Runtime.getRuntime().removeShutdownHook(hook);
        } catch (IllegalStateException ignored) {
          // JVM is already shutting down.
        }
      }
      return;
    }

    if (!abiApks.isEmpty()) {
      Map.Entry<String, Path> selected = selectAbiApk(pkg, abiApks);
      splits = new LinkedHashMap<>();
      splits.put("base", selected.getValue());
      log.printf("install: %s: selected %s APK%n", pkg, selected.getKey());
    }

    if (needsSign || useDebugKey || keyProperties != null) {
      Path tmpDir = Files.createTempDirectory("rdf-install-");
      Thread hook = new Thread(() -> deleteTree(tmpDir), "rdf-install-cleanup");
      Runtime.getRuntime().addShutdownHook(hook);
      try {
        SigningKey key = useDebugKey
            ? resolveDebugKey(env, debugKeystoreArg, debugAlias, debugStorePass, debugKeyPass, tmpDir)
            : resolveKey(cwd, appDir, env, keyProperties, config, true);
        Map<String, Path> signedSplits = new LinkedHashMap<>();
        for (Map.Entry<String, Path> e : splits.entrySet()) {
          Path signed = tmpDir.resolve(e.getKey() + ".apk");
          apkSigner.sign(key, e.getValue(), signed, minSdk, v1, v2, v3);
          signedSplits.put(e.getKey(), signed);
        }
        installSplits(pkg, signedSplits, launch, log);
      } finally {
        deleteTree(tmpDir);
        try {
          Runtime.getRuntime().removeShutdownHook(hook);
        } catch (IllegalStateException ignored) {
          // JVM is already shutting down.
        }
      }
      return;
    }

    installSplits(pkg, splits, launch, log);
  }
}
