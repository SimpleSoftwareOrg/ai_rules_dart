// AGP packaging glob rules (`keepDebugSymbols`, `excludes`, `pickFirsts`), checked on any host.
package rules_flutter.android;

import java.util.List;

public final class PackagingPatternsTest {
  private static int failures = 0;

  private static void expect(PackagingPatterns patterns, String name, boolean match) {
    if (patterns.matches(name) != match) {
      System.err.println("FAIL: " + name + " should " + (match ? "" : "not ") + "match");
      failures++;
    }
  }

  public static void main(String[] args) {
    PackagingPatterns p = new PackagingPatterns(List.of(
        "**/libfoo.so",
        "lib/arm64-v8a/libbar.so",
        "/lib/armeabi-v7a/libbaz.so",
        "lib/*/libabi_*.so"));
    expect(p, "lib/arm64-v8a/libfoo.so", true);
    expect(p, "lib/x86_64/libfoo.so", true);
    expect(p, "lib/arm64-v8a/libbar.so", true);
    expect(p, "lib/x86_64/libbar.so", false);
    expect(p, "lib/armeabi-v7a/libbaz.so", true);
    expect(p, "lib/arm64-v8a/libbaz.so", false);
    expect(p, "lib/arm64-v8a/libabi_test.so", true);
    expect(p, "lib/arm64-v8a/other.so", false);
    expect(p, "x/lib/arm64-v8a/libbar.so", false);

    PackagingPatterns empty = new PackagingPatterns(List.of());
    expect(empty, "lib/arm64-v8a/libfoo.so", false);

    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
