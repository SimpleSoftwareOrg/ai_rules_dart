// The Gradle repositories of the pin (`RdfRepositories` in model.init.gradle, extracted): which ones a
// project resolves from, and which addresses hold a login, so that the pin refuses them with an error
// that names only the server.
package rules_flutter.android;

import java.util.List;
import java.util.Map;

public final class RepositoriesTest {
  public static void main(String[] args) {
    int failures = 0;
    Map<String, String> none = Map.of();
    Map<String, String> settings = Map.of("maven", "https://settings.example.com/");
    Map<String, String> own = Map.of("maven", "https://own.example.com/");
    for (Object[] c : new Object[][] {
        {"PREFER_PROJECT", settings, own, own},
        {"PREFER_PROJECT", settings, none, settings},
        {"PREFER_PROJECT", none, own, own},
        {"PREFER_SETTINGS", settings, own, settings},
        {"PREFER_SETTINGS", none, own, own},
        {"FAIL_ON_PROJECT_REPOS", settings, none, settings},
    }) {
      @SuppressWarnings("unchecked")
      Object got = RdfRepositories.ofProject((String) c[0], (Map<String, String>) c[1], (Map<String, String>) c[2]);
      if (!got.equals(c[3])) {
        System.err.println("FAIL: " + c[0] + ", settings " + c[1] + ", own " + c[2] + ": " + got);
        failures++;
      }
    }
    for (String url : List.of(
        "https://rdf-user:made-up-word@maven.example.com/releases/",
        "https://made-up-word@maven.example.com:8443/releases/",
        "http://maven.example.com/releases?token=made-up-word",
        "https://maven.example.com?token=made-up-word",
        "https://dl.cloudsmith.io/made-up-word/org/repo/maven/",
        "https://DL.cloudsmith.io:443/made-up-word/org/repo/maven/")) {
      String shown = RdfRepositories.server(url) + " " + RdfRepositories.withoutLogin(url);
      if (!RdfRepositories.holdsLogin(url) || shown.contains("made-up-word") || !shown.contains(".")) {
        System.err.println("FAIL: a login is not seen, or shown: " + url + ", shown " + shown);
        failures++;
      }
    }
    // No address the rules can take apart: the server is not shown, since it could be a piece of the password.
    for (String url : List.of(
        "https://rdf-user:made?up@maven.example.com/releases/",
        "https://rdf-user:made/up@maven.example.com/releases/",
        "https://rdf-user:made#up@maven.example.com/releases/",
        "https://rdf-user:12?up@maven.example.com/releases/")) {
      String shown = RdfRepositories.server(url) + " " + RdfRepositories.withoutLogin(url);
      if (!RdfRepositories.holdsLogin(url) || shown.contains("made") || shown.contains("12") || shown.contains("up")) {
        System.err.println("FAIL: a login is not seen, or a piece of it shown: " + url + ", shown " + shown);
        failures++;
      }
    }
    for (String url : List.of(
        "https://maven.example.com/releases/",
        "https://maven.example.com:8443/@scope/releases/",
        "http://[::1]:8081/releases/",
        "https://dl.cloudsmith.io/public/org/repo/maven/",
        "https://dl.cloudsmith.io/basic/org/repo/maven/",
        "file:/srv/a@b/repo/",
        "file:///srv/a@b/repo/")) {
      if (RdfRepositories.holdsLogin(url) || !RdfRepositories.withoutLogin(url).equals(url)) {
        System.err.println("FAIL: an address without a login is refused: " + url);
        failures++;
      }
    }
    // Why a download failed is named, without the login that an address in it can hold.
    String reason = RdfRepositories.reason(new RuntimeException("Could not resolve a:b:1.",
        new java.io.IOException("Could not GET 'https://rdf-user:made-up-word@maven.example.com/a.pom?token=made-up-word'. Received status code 503")));
    if (!reason.equals(" (Could not GET 'maven.example.com'. Received status code 503)")) {
      System.err.println("FAIL: the reason of a failed download reads:" + reason);
      failures++;
    }
    if (!RdfRepositories.reason(new RuntimeException("Could not find a:b:1.")).isEmpty()) {
      System.err.println("FAIL: a failure without a cause has a reason");
      failures++;
    }
    // Every address in a failure line keeps only its server, including other schemes and passwords with a quote.
    for (String[] c : new String[][] {
        {"Searched in: http://rdf-user:made-up-word@127.0.0.1:8080/m/a.pom", "Searched in: 127.0.0.1:8080"},
        {"Could not GET 'https://rdf-user:made'up@maven.example.com/a.pom'.", "Could not GET 'maven.example.com'."},
        {"Could not GET \"https://rdf-user:made\"up@maven.example.com/a.pom\".", "Could not GET \"maven.example.com\"."},
        {"Failed at sftp://rdf-user:made-up-word@sftp.example.com:22/repo/a.pom.", "Failed at sftp.example.com:22."},
        {"Failed at s3://key:made-up-word@bucket.example.com/a.pom", "Failed at bucket.example.com"},
        {"Missing [https://rdf-user:made-up-word@maven.example.com/a.pom], local file:///srv/a@b/repo/", "Missing [maven.example.com], local file:///srv/a@b/repo/"},
    }) {
      String got = RdfRepositories.withoutLogins(c[0]);
      if (!got.equals(c[1]) || got.contains("made-up-word") || got.contains("made'up") || got.contains("made\"up")) {
        System.err.println("FAIL: withoutLogins(" + c[0] + "): " + got);
        failures++;
      }
    }
    String quotedCause = RdfRepositories.reason(new RuntimeException("Could not resolve a:b:1.",
        new java.io.IOException("Could not GET 'https://rdf-user:made'up@maven.example.com/a.pom'. Received status code 403")));
    if (!quotedCause.equals(" (Could not GET 'maven.example.com'. Received status code 403)")) {
      System.err.println("FAIL: quoted password in cause reads:" + quotedCause);
      failures++;
    }
    String dquotedCause = RdfRepositories.reason(new RuntimeException("Could not resolve a:b:1.",
        new java.io.IOException("Could not GET \"https://rdf-user:made\"up@maven.example.com/a.pom\". Received status code 403")));
    if (!dquotedCause.equals(" (Could not GET \"maven.example.com\". Received status code 403)")) {
      System.err.println("FAIL: double-quoted password in cause reads:" + dquotedCause);
      failures++;
    }
    if (failures > 0) System.exit(1);
    System.out.println("repositories_test ok");
  }
}
