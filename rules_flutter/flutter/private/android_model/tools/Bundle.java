// An app bundle (.aab): the base module put together as AGP's module task does it, then bundletool
// (the version AGP builds bundles with, from the pin), configured as AGP's bundle task configures it.
//
//   base.zip   manifest/AndroidManifest.xml and resources.pb, res/  the linked resources, proto format
//              dex/classes.dex, ...                                the final dex files
//              lib/<abi>/*.so                                      native libraries
//              assets/...                                          assets and the Flutter payload
//              root/...                                            Java resources
//   BUNDLE-METADATA/<directory>/<name>                             the mapping file, the baseline profile, the
//                                                                  dependency report, native debug symbols
package rules_flutter.android;

import com.android.apksig.ApkSigner;
import com.android.apksig.ApkSignerEngine;
import com.android.apksig.DefaultApkSignerEngine;
import com.android.apksig.apk.ApkFormatException;
import com.android.bundle.Config;
import com.android.tools.build.libraries.metadata.AppDependencies;
import com.android.tools.build.libraries.metadata.Library;
import com.android.tools.build.libraries.metadata.Repository;
import com.android.tools.build.bundletool.commands.BuildBundleCommand;
import com.google.common.collect.ImmutableList;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.zip.CRC32;
import java.util.zip.Deflater;

final class Bundle {
  /**
   * `dependencies --out dependencies.pb --library <group:name:version>|<repository index or -1>|<sha256 or empty> ...
   * --library-dependencies <index>=<index>,... --module-dependency <index> --repository maven|ivy=<url>`:
   * the dependency report AGP puts into an app bundle (its PerModuleReportDependenciesTask), from what
   * the pin recorded, in the pin's order, written by AGP's own message classes (bundletool's classes
   * of the same message encode it otherwise): the same bytes.
   */
  static void dependencies(List<String> args) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of());
    AppDependencies.Builder report = AppDependencies.newBuilder();
    for (String spec : a.all("--library")) {
      String[] parts = spec.split("\\|", -1);
      Library.Builder library = report.addLibraryBuilder();
      if (!parts[0].isEmpty()) {
        String[] coordinate = parts[0].split(":", 3);
        library.getMavenLibraryBuilder().setGroupId(coordinate[0]).setArtifactId(coordinate[1]).setVersion(coordinate[2]);
      }
      int repository = Integer.parseInt(parts[1]);
      if (repository >= 0) library.getRepoIndexBuilder().setValue(repository);
      if (!parts[2].isEmpty()) library.getDigestsBuilder().setSha256(com.google.protobuf.ByteString.copyFrom(java.util.HexFormat.of().parseHex(parts[2])));
    }
    for (String spec : a.all("--library-dependencies")) {
      int eq = spec.indexOf('=');
      var dependencies = report.addLibraryDependenciesBuilder().setLibraryIndex(Integer.parseInt(spec.substring(0, eq)));
      for (String index : spec.substring(eq + 1).split(",")) dependencies.addLibraryDepIndex(Integer.parseInt(index));
    }
    for (String spec : a.all("--repository")) {
      int eq = spec.indexOf('=');
      Repository.Builder repository = report.addRepositoriesBuilder();
      if (spec.startsWith("ivy=")) {
        repository.getIvyRepoBuilder().setUrl(spec.substring(eq + 1));
      } else {
        repository.getMavenRepoBuilder().setUrl(spec.substring(eq + 1));
      }
    }
    var module = report.addModuleDependenciesBuilder().setModuleName("base");
    for (String index : a.all("--module-dependency")) module.addDependencyIndex(Integer.parseInt(index));
    try (java.io.OutputStream out = Files.newOutputStream(Paths.get(a.one("--out")))) {
      report.build().writeTo(out);
    }
  }

  static int run(List<String> args, PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of("--uncompressed-native-libs", "--unsigned", "--no-store-archive"));
    Path out = Paths.get(a.one("--out")).toAbsolutePath();
    Files.createDirectories(out.getParent());
    Path work = Files.createTempDirectory(out.getParent(), "bundle");
    List<ZipArchive.ZipIn> open = new ArrayList<>();
    try {
      Path module = work.resolve("base.zip");
      try (Apk.ZipWriter z = new Apk.ZipWriter(module)) {
        ZipArchive.ZipIn res = new ZipArchive.ZipIn(Paths.get(a.one("--resources")));
        open.add(res);
        for (ZipArchive.Entry e : res.entries) {
          if (e.name.endsWith("/")) continue;
          z.copy(res, e, e.name.equals("AndroidManifest.xml") ? "manifest/AndroidManifest.xml" : e.name, 1);
        }
        int dex = 0;
        for (String d : a.all("--dex")) {
          if (d.endsWith(".dex")) {
            dex++;
            z.add(dex == 1 ? "dex/classes.dex" : "dex/classes" + dex + ".dex", Files.readAllBytes(Paths.get(d)), Apk.DEFLATE_DEFAULT, 1);
            continue;
          }
          ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(d));
          open.add(in);
          List<ZipArchive.Entry> es = new ArrayList<>(in.entries);
          es.removeIf(e -> !e.name.endsWith(".dex"));
          es.sort((x, y) -> {
            int c = Integer.compare(x.name.length(), y.name.length());
            return c != 0 ? c : x.name.compareTo(y.name);
          });
          for (ZipArchive.Entry e : es) {
            dex++;
            z.copy(in, e, dex == 1 ? "dex/classes.dex" : "dex/classes" + dex + ".dex", 1);
          }
        }
        Apk.Patterns jniExcludes = new Apk.Patterns(a.all("--jni-exclude"));
        Apk.Patterns jniPickFirsts = new Apk.Patterns(a.all("--jni-pick-first"));
        Map<String, Path> natives = new LinkedHashMap<>();
        for (String spec : a.all("--native")) {
          int eq = spec.indexOf('=');
          Path file = Paths.get(spec.substring(eq + 1));
          String name = "lib/" + spec.substring(0, eq) + "/" + file.getFileName();
          if (jniExcludes.matches(name)) continue;
          Path first = natives.get(name);
          if (first == null) {
            Apk.checkElf(name, file);
            natives.put(name, file);
          } else if (!jniPickFirsts.matches(name) && Files.mismatch(first, file) != -1) {
            throw new IOException(name + " comes from " + first + " and from " + file + " with different content; "
                + "choose one with `packaging { jniLibs { pickFirsts += \"" + name + "\" } }` in the app's Gradle file and pin again");
          }
        }
        for (Map.Entry<String, Path> n : natives.entrySet()) z.store(n.getKey(), n.getValue(), 1);
        Apk.copyZipEntries(z, open, a.all("--zip"), List.of(), jniExcludes, jniPickFirsts, natives, 1, 1);
        for (String spec : a.all("--root-entry")) {
          int eq = spec.indexOf('=');
          z.add("root/" + spec.substring(0, eq), Files.readAllBytes(Paths.get(spec.substring(eq + 1))), Apk.DEFLATE_DEFAULT, 1);
        }
        Apk.writeJavaResources(z, open, a.all("--java-res"), new Apk.Patterns(a.all("--exclude")), new Apk.Patterns(a.all("--pick-first")),
            new Apk.Patterns(a.all("--merge")), Apk.DEFLATE_DEFAULT, name -> false, "root/");
      }

      // AGP's PackageBundleTask: a split dimension is named only to switch it off; native libraries
      // stay uncompressed (at 16 KB boundaries) in the APKs unless the app packages them the legacy way.
      Config.SplitsConfig.Builder splits = Config.SplitsConfig.newBuilder();
      for (String dimension : a.all("--no-split")) {
        splits.addSplitDimension(Config.SplitDimension.newBuilder().setValue(Config.SplitDimension.Value.valueOf(dimension)).setNegate(true));
      }
      Config.Optimizations.Builder optimizations = Config.Optimizations.newBuilder()
          .setSplitsConfig(splits)
          .setUncompressNativeLibraries(Config.UncompressNativeLibraries.newBuilder()
              .setEnabled(a.has("--uncompressed-native-libs"))
              .setAlignment(Config.UncompressNativeLibraries.PageAlignment.PAGE_ALIGNMENT_16K))
          .setStoreArchive(Config.StoreArchive.newBuilder().setEnabled(!a.has("--no-store-archive")));
      Config.BundleConfig config = Config.BundleConfig.newBuilder()
          .setType(Config.BundleConfig.BundleType.REGULAR)
          .setCompression(Config.Compression.newBuilder().addAllUncompressedGlob(a.all("--uncompressed-glob")))
          .setOptimizations(optimizations)
          .build();
      Path stored = work.resolve("stored.aab");
      BuildBundleCommand.Builder command = BuildBundleCommand.builder()
          .setUncompressedBundle(true)
          .setBundleConfig(config)
          .setOutputPath(stored)
          .setModulesPaths(ImmutableList.of(module));
      for (String spec : a.all("--metadata")) {
        int eq = spec.indexOf('=');
        String name = spec.substring(0, eq);
        int slash = name.lastIndexOf('/');
        Path file = Paths.get(spec.substring(eq + 1)).toAbsolutePath();
        if (Files.size(file) > 0) command.addMetadataFile(name.substring(0, slash), name.substring(slash + 1), file);
      }
      // Native debug symbols, as AGP's bundle task adds them: <abi>/<library>.sym (or .dbg).
      java.util.Set<String> symbols = new java.util.TreeSet<>();
      Path symbolsRoot = work.resolve("symbols").normalize();
      for (String zip : a.all("--symbols")) {
        ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(zip));
        open.add(in);
        for (ZipArchive.Entry e : in.entries) {
          if (e.name.endsWith("/") || !symbols.add(e.name)) continue;
          Path file = resolveSymbolPath(symbolsRoot, e.name, zip);
          Files.createDirectories(file.getParent());
          Files.write(file, in.content(e));
          command.addMetadataFile("com.android.tools.build.debugsymbols", e.name, file);
        }
      }
      command.build().execute();
      ApkSigner.SignerConfig signer = a.has("--unsigned")
          ? null
          : Apk.signer(a.one("--keystore"), a.one("--ks-pass"), a.one("--key-alias"), a.one("--key-pass"));
      int minSdk = signer == null ? 0 : Integer.parseInt(a.one("--min-sdk"));
      deflate(stored, out, signer, minSdk);
      Files.deleteIfExists(stored);
      return 0;
    } finally {
      for (ZipArchive.ZipIn in : open) {
        try {
          in.close();
        } catch (IOException ignored) {
          // Close remaining inputs and always delete the per-request temp directory.
        }
      }
      Release.deleteTree(work);
    }
  }

  /** Resolves a debug symbol zip entry under [symbolsRoot], rejecting path traversal or absolute paths. */
  static Path resolveSymbolPath(Path symbolsRoot, String entryName, String zipPath) throws IOException {
    Path root = symbolsRoot.normalize();
    Path resolved = root.resolve(entryName).normalize();
    if (entryName.startsWith("/")
        || entryName.startsWith("\\")
        || Paths.get(entryName).isAbsolute()
        || resolved.equals(root)
        || !resolved.startsWith(root)) {
      throw new IOException("invalid symbol zip entry " + entryName + " in " + zipPath);
    }
    return resolved;
  }

  /**
   * bundletool's stored bundle (`--uncompressed`) with every entry deflated as bundletool's own writer
   * deflates it (java.util.zip.ZipOutputStream at the default level, data descriptors, UTF-8 flag),
   * the entries compressed in parallel and written in their order: the same bytes as bundletool writes
   * when it compresses, in a fraction of the time (it deflates ~100 MB of libraries and symbols on one thread).
   */
  static void deflate(Path stored, Path out) throws IOException {
    deflate(stored, out, null, 0);
  }

  /**
   * Deflates `stored` in parallel and, when `signer` is non-null, signs it with v1 JAR signing in
   * the same pass, writing the exact bytes a second-pass {@link ApkSigner} run would produce.
   */
  static void deflate(Path stored, Path out, ApkSigner.SignerConfig signer, int minSdk) throws IOException {
    deflate(stored, out, signer, minSdk, BundleDeflate.ZIP32_LIMIT);
  }

  static void deflate(Path stored, Path out, ApkSigner.SignerConfig signer, int minSdk, long maxOffset) throws IOException {
    if (signer == null) {
      BundleDeflate.deflate(stored, out, maxOffset);
      return;
    }
    DefaultApkSignerEngine engine = createSignerEngine(signer, minSdk, true, false, false);
    try {
      engine.inputApkSigningBlock(null);
      BundleDeflate.deflate(stored, out, maxOffset, new SigningObserver(engine));
    } finally {
      engine.close();
    }
  }

  static DefaultApkSignerEngine createSignerEngine(ApkSigner.SignerConfig signer, int minSdk, boolean v1, boolean v2, boolean v3) throws IOException {
    try {
      DefaultApkSignerEngine.SignerConfig.Builder sc = new DefaultApkSignerEngine.SignerConfig.Builder(
          signer.getName(), signer.getKeyConfig(), signer.getCertificates(), signer.getDeterministicDsaSigning());
      if (signer.getMinSdkVersion() > 0) {
        sc.setLineageForMinSdkVersion(signer.getSigningCertificateLineage(), signer.getMinSdkVersion());
      }
      return new DefaultApkSignerEngine.Builder(List.of(sc.build()), minSdk)
          .setV1SigningEnabled(v1)
          .setV2SigningEnabled(v2)
          .setV3SigningEnabled(v3)
          .setVerityEnabled(false)
          .setDebuggableApkPermitted(true)
          .setOtherSignersSignaturesPreserved(false)
          .build();
    } catch (InvalidKeyException e) {
      throw new IOException("failed to initialize the signer", e);
    }
  }

  private static final class SigningObserver implements BundleDeflate.Observer {
    private final DefaultApkSignerEngine engine;
    private final Set<String> seenNames = new HashSet<>();
    private final Map<Integer, ApkSignerEngine.InspectJarEntryRequest> inputRequests = new ConcurrentHashMap<>();
    private final Map<Integer, ApkSignerEngine.InspectJarEntryRequest> outputRequests = new ConcurrentHashMap<>();

    SigningObserver(DefaultApkSignerEngine engine) {
      this.engine = engine;
    }

    @Override
    public Action prepare(int index, ZipArchive.Entry entry) throws IOException {
      if (!seenNames.add(entry.name)) {
        throw new IOException("Multiple ZIP entries with the same name: " + entry.name);
      }
      if ("pinlist.meta".equals(entry.name) || "stamp-cert-sha256".equals(entry.name)) {
        return Action.SKIP;
      }
      ApkSignerEngine.InputJarEntryInstructions instructions = engine.inputJarEntry(entry.name);
      ApkSignerEngine.InspectJarEntryRequest inputReq = instructions.getInspectJarEntryRequest();
      if (inputReq != null) inputRequests.put(index, inputReq);
      switch (instructions.getOutputPolicy()) {
        case OUTPUT: {
          ApkSignerEngine.InspectJarEntryRequest outputReq = engine.outputJarEntry(entry.name);
          if (outputReq != null) outputRequests.put(index, outputReq);
          return Action.INCLUDE;
        }
        case OUTPUT_BY_ENGINE:
        case SKIP:
          return inputReq != null ? Action.INSPECT_ONLY : Action.SKIP;
        default:
          throw new IllegalStateException("Unknown output policy: " + instructions.getOutputPolicy());
      }
    }

    @Override
    public void inspect(int index, ZipArchive.Entry entry, byte[] uncompressed) throws IOException {
      feedRequest(inputRequests.remove(index), uncompressed);
      feedRequest(outputRequests.remove(index), uncompressed);
    }

    private static void feedRequest(ApkSignerEngine.InspectJarEntryRequest req, byte[] data) throws IOException {
      if (req == null) return;
      req.getDataSink().consume(data, 0, data.length);
      req.done();
    }

    @Override
    public BundleDeflate.Result finish(
        FileChannel ch, ByteArrayOutputStream cen, int count, long pos, int newestTime, int newestDate, long maxOffset)
        throws IOException {
      try {
        ApkSignerEngine.OutputJarSignatureRequest sigReq = engine.outputJarEntries();
        if (sigReq != null) {
          int dosTime = ((newestDate & 0xffff) << 16) | (newestTime & 0xffff);
          for (ApkSignerEngine.OutputJarSignatureRequest.JarEntry je : sigReq.getAdditionalJarEntries()) {
            if (count + 1 >= 0xffff) {
              throw new IOException("app bundle has " + (count + 1) + " entries: zip64 is not written here");
            }
            if (pos >= maxOffset) {
              throw new IOException("app bundle over 4 GB: zip64 is not written here");
            }
            String name = je.getName();
            byte[] data = je.getData();
            feedRequest(engine.outputJarEntry(name), data);
            CRC32 crc = new CRC32();
            crc.update(data);
            byte[] packed = ZipArchive.deflate(data, Deflater.BEST_COMPRESSION);
            pos += BundleDeflate.writeDeflatedEntry(ch, cen, name, dosTime, crc.getValue(), packed, data.length, pos);
            if (pos >= maxOffset) {
              throw new IOException("app bundle over 4 GB: zip64 is not written here");
            }
            count++;
          }
          sigReq.done();
        }
        engine.outputDone();
        return new BundleDeflate.Result(count, pos);
      } catch (ApkFormatException | GeneralSecurityException e) {
        throw new IOException("failed to sign app bundle", e);
      }
    }
  }
}
