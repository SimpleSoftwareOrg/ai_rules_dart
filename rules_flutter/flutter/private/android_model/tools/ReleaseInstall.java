// `bazel run //:app_release_install` (and profile install): signs unsigned release/profile APKs
// with the user's key (or `--debug-key`) or builds device APKs from the app bundle (`--from-bundle`),
// then installs and starts the app via `Install`.
package rules_flutter.android;

import com.android.apksig.ApkSigner;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public final class ReleaseInstall {
  private static void signApk(
      Install.SigningKey key,
      Path unsignedApk,
      Path signedApk,
      int minSdk,
      Boolean v1,
      Boolean v2,
      Boolean v3)
      throws Exception {
    ApkSigner.SignerConfig signer = new ApkSigner.SignerConfig.Builder(
        key.keyAlias.toUpperCase(Locale.ROOT), key.privateKey, key.certificates).build();
    boolean jar = v1 != null ? v1 : minSdk < 24;
    Apk.sign(signer, unsignedApk, signedApk, minSdk, jar, v2 == null || v2, v3 != null && v3);
  }

  private static String runBundleTool(List<String> args, Map<String, String> extraEnv) throws Exception {
    String customBin = System.getenv("RDF_BUNDLETOOL_BIN");
    List<String> cmd = new ArrayList<>();
    if (customBin != null && !customBin.isEmpty()) {
      cmd.add(customBin);
    } else {
      boolean win = System.getProperty("os.name").toLowerCase(Locale.ROOT).contains("windows");
      String javaExe = Paths.get(System.getProperty("java.home"), "bin", win ? "java.exe" : "java").toString();
      cmd.add(javaExe);
      cmd.add("com.android.tools.build.bundletool.BundleToolMain");
    }
    cmd.addAll(args);
    ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true);
    if (customBin == null || customBin.isEmpty()) {
      String cp = System.getProperty("java.class.path");
      if (cp != null && !cp.isEmpty()) pb.environment().put("CLASSPATH", cp);
    }
    if (extraEnv != null) pb.environment().putAll(extraEnv);
    Process p = pb.start();
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    p.getInputStream().transferTo(out);
    int rc = p.waitFor();
    String text = out.toString(StandardCharsets.UTF_8);
    if (rc != 0) {
      throw new Install.Fail("bundletool " + args.get(0) + " failed:\n" + text);
    }
    return text;
  }

  public static void main(String[] args) throws Exception {
    try {
      new Install(ReleaseInstall::signApk, ReleaseInstall::runBundleTool)
          .execute(args, System.getenv(), System.out);
    } catch (Install.Fail f) {
      System.err.println("install: " + f.getMessage());
      System.exit(1);
    }
  }
}
