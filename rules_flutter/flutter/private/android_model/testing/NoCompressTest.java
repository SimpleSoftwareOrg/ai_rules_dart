// What a zip part stores rather than deflates (see NoCompress.java), checked on any host: the debug
// kernel, whatever the app is called, media as AGP stores it, and the user's `androidResources.noCompress`.
package rules_flutter.android;

import java.util.List;

public final class NoCompressTest {
  private static int failures = 0;

  private static void expect(String name, boolean stored) {
    if (NoCompress.stored(name) != stored) {
      System.err.println("FAIL: " + name + " should " + (stored ? "" : "not ") + "be stored");
      failures++;
    }
  }

  private static void expectExtra(String name, List<String> extra, boolean stored) {
    if (NoCompress.stored(name, extra) != stored) {
      System.err.println("FAIL: " + name + " with " + extra + " should " + (stored ? "" : "not ") + "be stored");
      failures++;
    }
  }

  public static void main(String[] args) {
    expect("assets/flutter_assets/kernel_blob.bin", true);
    expect("kernel_blob.bin", true);
    expect("assets/flutter_assets/assets/photo.PNG", true);
    expect("assets/flutter_assets/assets/model.tflite", true);
    expect("assets/flutter_assets/assets/photo.webp", true);
    expect("assets/flutter_assets/assets/weights.bin", false);
    expect("assets/flutter_assets/AssetManifest.bin", false);
    expect("assets/flutter_assets/NOTICES.Z", false);
    expect("assets/flutter_assets/isolate_snapshot_data", false);
    expect("assets/flutter_assets/fonts/MaterialIcons-Regular.otf", false);
    expect("assets/dir.png/readme", false);

    // User's `androidResources.noCompress`: the plain ending of the name, in any case.
    List<String> noDot = List.of("model");
    expectExtra("assets/x.model", noDot, true);
    expectExtra("assets/flutter_assets/X.MODEL", noDot, true);
    expectExtra("assets/x.supermodel", noDot, true);
    expectExtra("assets/xmodel", noDot, true);
    expectExtra("assets/model.x", noDot, false);
    expectExtra("assets/dir.model/readme", noDot, false);
    expectExtra("assets/x.bin", noDot, false);

    List<String> withDot = List.of(".model", ".tar.gz");
    expectExtra("assets/x.model", withDot, true);
    expectExtra("assets/bundle.TAR.GZ", withDot, true);
    expectExtra("assets/model", withDot, false);
    expectExtra("assets/x.supermodel", withDot, false);
    expectExtra("assets/dir.model/readme", withDot, false);

    // Path pattern inside assets.
    expectExtra("assets/custom/raw.dat", List.of("custom/raw.dat"), true);
    expectExtra("assets/other/raw.dat", List.of("custom/raw.dat"), false);

    // Empty string in noCompress: nothing is compressed.
    List<String> storeAll = List.of("");
    if (!NoCompress.storesAll(storeAll) || NoCompress.storesAll(noDot)) {
      System.err.println("FAIL: storesAll mismatch");
      failures++;
    }
    expectExtra("assets/flutter_assets/assets/weights.bin", storeAll, true);
    expectExtra("assets/plain", storeAll, true);
    expectExtra("assets/dir/readme.txt", storeAll, true);

    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
