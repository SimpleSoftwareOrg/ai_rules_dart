// The checked-in debug key (//flutter/private/android_model:debug.keystore) has the alias, passwords and
// fingerprints that docs/android-model.md gives ("Debug key"): a developer registers them with a service
// such as Google Sign-In. The key store is a resource of the test; a pre-commit hook
// (android-debug-key-doc) checks that the docs give the fingerprints below.
package rules_flutter.android.testing;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.util.HexFormat;

public final class DebugKeyTest {
  static final String[][] FINGERPRINTS = {
    {"SHA-1", "1F:10:FA:A9:3C:CF:EC:D0:25:F5:2A:2E:34:40:06:05:F5:29:26:74"},
    {"SHA-256", "52:51:B8:CA:16:B7:7E:2A:67:DF:F6:09:23:9F:EC:13:25:72:A3:9D:B7:90:5A:0B:FE:B2:D9:98:CD:36:B9:B5"},
  };

  public static void main(String[] args) throws Exception {
    String store = "flutter/private/android_model/debug.keystore";
    byte[] bytes;
    try (InputStream in = DebugKeyTest.class.getClassLoader().getResourceAsStream(store)) {
      if (in == null) throw new AssertionError("no resource " + store + " on the class path");
      bytes = in.readAllBytes();
    }
    KeyStore ks = KeyStore.getInstance("PKCS12");
    ks.load(new ByteArrayInputStream(bytes), "android".toCharArray());
    if (!ks.isKeyEntry("androiddebugkey") || ks.getKey("androiddebugkey", "android".toCharArray()) == null) {
      throw new AssertionError(store + " has no key androiddebugkey with the password android");
    }
    byte[] der = ks.getCertificate("androiddebugkey").getEncoded();
    int failures = 0;
    for (String[] f : FINGERPRINTS) {
      String got = HexFormat.ofDelimiter(":").withUpperCase().formatHex(MessageDigest.getInstance(f[0]).digest(der));
      if (!got.equals(f[1])) {
        System.err.println("FAIL: the " + f[0] + " of " + store + " is " + got + ", not " + f[1] + " (update this test and docs/android-model.md)");
        failures++;
      }
    }
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
