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

import com.android.bundle.Config;
import com.android.tools.build.libraries.metadata.AppDependencies;
import com.android.tools.build.libraries.metadata.Library;
import com.android.tools.build.libraries.metadata.Repository;
import com.android.tools.build.bundletool.commands.BuildBundleCommand;
import com.google.common.collect.ImmutableList;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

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

  // LAB: RDF_BUNDLE_SERIAL=1 keeps bundletool's own (one-thread) deflate; RDF_BUNDLE_TIMES=1 prints the phases.
  static final boolean LAB_SERIAL = "1".equals(System.getenv("RDF_BUNDLE_SERIAL"));
  // LAB round 2: RDF_BUNDLE_MODE=serial (main), parallel (round 1: deflate in parallel, then sign), signstored (default:
  // sign the stored bundle, then deflate in parallel; the signature is over the entries' content, so it holds).
  // LAB aab-sign: streamsign (default) = deflate in parallel and sign in the same pass: every entry's SHA-256 is taken
  // in the deflate workers from the bytes they already hold, apksig's own engine makes the JAR signature from them and
  // the three signature entries are written as ApkSigner writes them (after the entries, deflated by apksig).
  static final String LAB_MODE = LAB_SERIAL ? "serial" : System.getenv().getOrDefault("RDF_BUNDLE_MODE", "streamsign");

  static int run(List<String> args, PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of("--uncompressed-native-libs", "--unsigned", "--no-store-archive"));
    Path out = Paths.get(a.one("--out")).toAbsolutePath();
    long labT0 = System.nanoTime();
    StringBuilder labMarks = new StringBuilder();
    java.util.function.Consumer<String> lab = m -> labMarks.append(' ').append(m).append(' ').append((System.nanoTime() - labT0) / 1000000);
    Path work = Files.createTempDirectory(out.getParent(), "bundle");
    List<Apk.ZipIn> open = new ArrayList<>();
    try {
      Path module = work.resolve("base.zip");
      try (Apk.ZipWriter z = new Apk.ZipWriter(module)) {
        Apk.ZipIn res = new Apk.ZipIn(Paths.get(a.one("--resources")));
        open.add(res);
        for (Apk.Entry e : res.entries) {
          if (e.name.endsWith("/")) continue;
          z.copy(res, e, e.name.equals("AndroidManifest.xml") ? "manifest/AndroidManifest.xml" : e.name, 1);
        }
        int dex = 0;
        for (String d : a.all("--dex")) {
          Apk.ZipIn in = new Apk.ZipIn(Paths.get(d));
          open.add(in);
          List<Apk.Entry> es = new ArrayList<>(in.entries);
          es.removeIf(e -> !e.name.endsWith(".dex"));
          es.sort((x, y) -> {
            int c = Integer.compare(x.name.length(), y.name.length());
            return c != 0 ? c : x.name.compareTo(y.name);
          });
          for (Apk.Entry e : es) {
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
        for (String part : a.all("--zip")) {
          Apk.ZipIn in = new Apk.ZipIn(Paths.get(part));
          open.add(in);
          for (Apk.Entry e : in.entries) {
            if (e.name.endsWith("/") || z.has(e.name)) continue;
            boolean lib = e.name.startsWith("lib/") && e.name.endsWith(".so");
            if (lib && jniExcludes.matches(e.name)) continue;
            if (lib) Apk.checkElf(e.name, in.content(e));
            z.copy(in, e, e.name, 1);
          }
        }
        for (String spec : a.all("--root-entry")) {
          int eq = spec.indexOf('=');
          z.add("root/" + spec.substring(0, eq), Files.readAllBytes(Paths.get(spec.substring(eq + 1))), Apk.DEFLATE_DEFAULT, 1);
        }
        Apk.writeJavaResources(z, open, a.all("--java-res"), new Apk.Patterns(a.all("--exclude")), new Apk.Patterns(a.all("--pick-first")),
            new Apk.Patterns(a.all("--merge")), Apk.DEFLATE_DEFAULT, "root/");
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
      lab.accept("module_zip");
      Path unsigned = work.resolve("unsigned.aab");
      Path stored = work.resolve("stored.aab");
      BuildBundleCommand.Builder command = BuildBundleCommand.builder()
          .setUncompressedBundle(!LAB_MODE.equals("serial"))
          .setBundleConfig(config)
          .setOutputPath(LAB_MODE.equals("serial") ? unsigned : stored)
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
      for (String zip : a.all("--symbols")) {
        Apk.ZipIn in = new Apk.ZipIn(Paths.get(zip));
        open.add(in);
        for (Apk.Entry e : in.entries) {
          if (e.name.endsWith("/") || !symbols.add(e.name)) continue;
          Path file = work.resolve("symbols").resolve(e.name);
          Files.createDirectories(file.getParent());
          Files.write(file, in.content(e));
          command.addMetadataFile("com.android.tools.build.debugsymbols", e.name, file);
        }
      }
      lab.accept("symbols_written");
      command.build().execute();
      lab.accept("bundletool");
      if (LAB_MODE.equals("streamsign") && !a.has("--unsigned")) {
        deflate(stored, out, Apk.signer(a.one("--keystore"), "android", "androiddebugkey", "android"), Integer.parseInt(a.one("--min-sdk")));
        lab.accept("deflated_signed");
      } else if (LAB_MODE.equals("signstored") && !a.has("--unsigned")) {
        Path storedSigned = work.resolve("stored-signed.aab");
        debugSign(a, stored, storedSigned);
        lab.accept("signed_stored");
        deflate(storedSigned, out);
        lab.accept("deflated");
      } else {
        if (!LAB_MODE.equals("serial")) {
          deflate(stored, unsigned);
          lab.accept("deflated");
        }
        if (a.has("--unsigned")) {
          // Signed outside the build (see Sign.java).
          Files.move(unsigned, out, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        } else {
          debugSign(a, unsigned, out);
        }
      }
      lab.accept("signed");
      return 0;
    } finally {
      for (Apk.ZipIn in : open) in.close();
      Release.deleteTree(work);
      lab.accept("cleaned");
      if (System.getenv("RDF_BUNDLE_TIMES") != null) err.println("lab-phases" + labMarks);
    }
  }

  /** The debug key; a bundle is signed as a jar. */
  static void debugSign(AndroidTool.Args a, Path in, Path out) throws Exception {
    new com.android.apksig.ApkSigner.Builder(List.of(Apk.signer(a.one("--keystore"), "android", "androiddebugkey", "android")))
        .setInputApk(in.toFile())
        .setOutputApk(out.toFile())
        .setMinSdkVersion(Integer.parseInt(a.one("--min-sdk")))
        .setV1SigningEnabled(true)
        .setV2SigningEnabled(false)
        .setV3SigningEnabled(false)
        .setV4SigningEnabled(false)
        .build()
        .sign();
  }

  /**
   * bundletool's stored bundle (`--uncompressed`) with every entry deflated as bundletool's own writer
   * deflates it (java.util.zip.ZipOutputStream at the default level, data descriptors, UTF-8 flag),
   * the entries compressed in parallel and written in their order: the same bytes as bundletool writes
   * when it compresses, in a fraction of the time (it deflates ~100 MB of libraries and symbols on one thread).
   */
  static void deflate(Path stored, Path out) throws Exception {
    deflate(stored, out, null, 0);
  }

  /** With `signer`, also the JAR signature ApkSigner (v1 only) would add, computed in the same pass. */
  static void deflate(Path stored, Path out, com.android.apksig.ApkSigner.SignerConfig signer, int minSdk) throws Exception {
    com.android.apksig.DefaultApkSignerEngine engine = null;
    if (signer != null) {
      com.android.apksig.DefaultApkSignerEngine.SignerConfig config = new com.android.apksig.DefaultApkSignerEngine.SignerConfig.Builder(
          signer.getName(), signer.getKeyConfig(), signer.getCertificates(), signer.getDeterministicDsaSigning()).build();
      engine = new com.android.apksig.DefaultApkSignerEngine.Builder(List.of(config), minSdk)
          .setV1SigningEnabled(true).setV2SigningEnabled(false).setV3SigningEnabled(false).setVerityEnabled(false)
          .setDebuggableApkPermitted(true).setOtherSignersSignaturesPreserved(false).build();
    }
    java.util.concurrent.ExecutorService pool = java.util.concurrent.Executors.newFixedThreadPool(
        Math.max(1, Runtime.getRuntime().availableProcessors()));
    try (Apk.ZipIn in = new Apk.ZipIn(stored);
        java.nio.channels.FileChannel ch = java.nio.channels.FileChannel.open(out, java.nio.file.StandardOpenOption.CREATE,
            java.nio.file.StandardOpenOption.WRITE, java.nio.file.StandardOpenOption.TRUNCATE_EXISTING)) {
      List<Apk.Entry> es = in.entries;
      int n = es.size();
      @SuppressWarnings("unchecked")
      java.util.concurrent.Future<byte[]>[] packed = new java.util.concurrent.Future[n];
      Integer[] order = new Integer[n];
      for (int i = 0; i < n; i++) order[i] = i;
      java.util.Arrays.sort(order, (x, y) -> Long.compare(es.get(y).usize, es.get(x).usize)); // the largest first
      com.android.apksig.ApkSignerEngine.InspectJarEntryRequest[] inspect = new com.android.apksig.ApkSignerEngine.InspectJarEntryRequest[n];
      if (engine != null) {
        // As ApkSigner: each entry announced as an input kept in the output, then as an output entry; the engine
        // asks for the content of those it signs. The requests are independent: each one digests in its worker.
        engine.inputApkSigningBlock(null);
        for (int i = 0; i < n; i++) {
          com.android.apksig.ApkSignerEngine.InputJarEntryInstructions ins = engine.inputJarEntry(es.get(i).name);
          if (ins.getOutputPolicy() != com.android.apksig.ApkSignerEngine.InputJarEntryInstructions.OutputPolicy.OUTPUT || ins.getInspectJarEntryRequest() != null) {
            throw new IOException("lab streamsign: input entry " + es.get(i).name + " is not a plain entry");
          }
        }
        for (int i = 0; i < n; i++) inspect[i] = engine.outputJarEntry(es.get(i).name);
      }
      for (int i : order) {
        Apk.Entry e = es.get(i);
        if (e.method == 8) continue; // copied as it is, below
        com.android.apksig.ApkSignerEngine.InspectJarEntryRequest r = inspect[i];
        packed[i] = pool.submit(() -> {
          byte[] content = in.content(e);
          if (r != null) r.getDataSink().consume(content, 0, content.length);
          return Apk.deflate(content, java.util.zip.Deflater.DEFAULT_COMPRESSION);
        });
      }
      java.io.ByteArrayOutputStream cen = new java.io.ByteArrayOutputStream();
      byte[][] cenIn = in.centralRecords();
      long pos = 0;
      int maxDate = -1, maxTime = -1;
      int count = n;
      for (int i = 0; i < n; i++) {
        Apk.Entry e = es.get(i);
        if (e.method == 8) {
          // An entry that is deflated already (apksig's signature files): its local record and its
          // central directory record as they are, at the new offset.
          byte[] rec = in.localRecord(e);
          java.nio.ByteBuffer c = java.nio.ByteBuffer.wrap(cenIn[i].clone()).order(java.nio.ByteOrder.LITTLE_ENDIAN);
          c.putInt(42, (int) pos);
          cen.write(c.array());
          java.nio.ByteBuffer r = java.nio.ByteBuffer.wrap(rec);
          while (r.hasRemaining()) ch.write(r);
          pos += rec.length;
          continue;
        }
        int dostime = in.dosTime(e);
        byte[] data = packed[i].get();
        packed[i] = null;
        if (inspect[i] != null) inspect[i].done();
        int date = dostime >>> 16, time = dostime & 0xffff;
        if (date > maxDate || (date == maxDate && time > maxTime)) {
          maxDate = date;
          maxTime = time;
        }
        byte[] name = e.name.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        java.nio.ByteBuffer h = java.nio.ByteBuffer.allocate(30 + name.length).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        h.putInt(0x04034b50).putShort((short) 20).putShort((short) 0x0808).putShort((short) 8).putInt(dostime);
        h.putInt(0).putInt(0).putInt(0).putShort((short) name.length).putShort((short) 0).put(name);
        java.nio.ByteBuffer d = java.nio.ByteBuffer.allocate(16).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        d.putInt(0x08074b50).putInt((int) e.crc).putInt(data.length).putInt((int) e.usize);
        java.nio.ByteBuffer c = java.nio.ByteBuffer.allocate(46 + name.length).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        c.putInt(0x02014b50).putShort((short) 20).putShort((short) 20).putShort((short) 0x0808).putShort((short) 8).putInt(dostime);
        c.putInt((int) e.crc).putInt(data.length).putInt((int) e.usize).putShort((short) name.length);
        c.putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0).putInt(0).putInt((int) pos).put(name);
        cen.write(c.array());
        h.flip();
        d.flip();
        java.nio.ByteBuffer[] parts = {h, java.nio.ByteBuffer.wrap(data), d};
        long len = 30 + name.length + data.length + 16;
        while (parts[2].hasRemaining()) ch.write(parts);
        pos += len;
        if (pos > 0xffffffffL) throw new IOException("app bundle over 4 GB: zip64 is not written here");
      }
      if (engine != null) {
        // ApkSigner's step 8: the signature entries after all others, deflated by apksig, dated as the newest entry.
        if (maxDate == -1) {
          maxDate = 0x3a21;
          maxTime = 0;
        }
        com.android.apksig.ApkSignerEngine.OutputJarSignatureRequest sig = engine.outputJarEntries();
        if (sig != null) {
          java.io.ByteArrayOutputStream records = new java.io.ByteArrayOutputStream();
          com.android.apksig.util.DataSink sink = com.android.apksig.util.DataSinks.asDataSink(records);
          for (com.android.apksig.ApkSignerEngine.OutputJarSignatureRequest.JarEntry j : sig.getAdditionalJarEntries()) {
            byte[] content = j.getData();
            com.android.apksig.internal.zip.ZipUtils.DeflateResult d = com.android.apksig.internal.zip.ZipUtils.deflate(java.nio.ByteBuffer.wrap(content));
            long at = pos + records.size();
            com.android.apksig.internal.zip.LocalFileRecord.outputRecordWithDeflateCompressedData(
                j.getName(), maxTime, maxDate, d.output, d.inputCrc32, d.inputSizeBytes, sink);
            com.android.apksig.internal.zip.CentralDirectoryRecord c = com.android.apksig.internal.zip.CentralDirectoryRecord.createWithDeflateCompressedData(
                j.getName(), maxTime, maxDate, d.inputCrc32, d.output.length, d.inputSizeBytes, at);
            java.nio.ByteBuffer cb = java.nio.ByteBuffer.allocate(c.getSize()).order(java.nio.ByteOrder.LITTLE_ENDIAN);
            c.copyTo(cb);
            cen.write(cb.array());
            count++;
            com.android.apksig.ApkSignerEngine.InspectJarEntryRequest r = engine.outputJarEntry(j.getName());
            if (r != null) {
              r.getDataSink().consume(content, 0, content.length);
              r.done();
            }
          }
          java.nio.ByteBuffer rb = java.nio.ByteBuffer.wrap(records.toByteArray());
          while (rb.hasRemaining()) ch.write(rb);
          pos += records.size();
          sig.done();
        }
        engine.outputDone();
      }
      byte[] cd = cen.toByteArray();
      java.nio.ByteBuffer end = java.nio.ByteBuffer.allocate(22).order(java.nio.ByteOrder.LITTLE_ENDIAN);
      end.putInt(0x06054b50).putShort((short) 0).putShort((short) 0).putShort((short) count).putShort((short) count);
      end.putInt(cd.length).putInt((int) pos).putShort((short) 0);
      end.flip();
      java.nio.ByteBuffer[] tail = {java.nio.ByteBuffer.wrap(cd), end};
      while (tail[1].hasRemaining()) ch.write(tail);
    } finally {
      pool.shutdownNow();
    }
  }
}
