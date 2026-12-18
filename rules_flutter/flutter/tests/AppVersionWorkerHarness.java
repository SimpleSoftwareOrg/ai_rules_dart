// Pure-JDK Bazel persistent-worker harness for testing `rdf_app_version` against real `WorkerSpawnRunner` requests.
package rules_flutter.android;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;

public final class AppVersionWorkerHarness {
  private static int dispatch(List<String> reqArgs, PrintStream err) throws Exception {
    if (reqArgs.isEmpty()) return 2;
    return switch (reqArgs.get(0)) {
      case "appversion" -> AppVersion.resolve(reqArgs.subList(1, reqArgs.size()), err);
      case "pagesize" -> PageSize.run(reqArgs.subList(1, reqArgs.size()), err);
      default -> 2;
    };
  }
  private static int skipWs(String s, int i) {
    while (i < s.length() && Character.isWhitespace(s.charAt(i))) i++;
    return i;
  }

  private static String readString(String s, int[] pos) {
    int i = pos[0] + 1;
    StringBuilder out = new StringBuilder();
    while (i < s.length()) {
      char c = s.charAt(i++);
      if (c == '"') {
        pos[0] = i;
        return out.toString();
      }
      if (c == '\\' && i < s.length()) {
        char e = s.charAt(i++);
        switch (e) {
          case '"', '\\', '/' -> out.append(e);
          case 'n' -> out.append('\n');
          case 'r' -> out.append('\r');
          case 't' -> out.append('\t');
          case 'u' -> {
            out.append((char) Integer.parseInt(s.substring(i, i + 4), 16));
            i += 4;
          }
          default -> out.append(e);
        }
      } else {
        out.append(c);
      }
    }
    throw new IllegalArgumentException("unterminated JSON string");
  }

  private static int skipValue(String s, int i) {
    i = skipWs(s, i);
    char c = s.charAt(i);
    if (c == '"') {
      int[] p = {i};
      readString(s, p);
      return p[0];
    }
    if (c == '{' || c == '[') {
      char open = c;
      char close = c == '{' ? '}' : ']';
      int depth = 1;
      i++;
      while (i < s.length() && depth > 0) {
        char ch = s.charAt(i);
        if (ch == '"') {
          int[] p = {i};
          readString(s, p);
          i = p[0];
        } else {
          if (ch == open) depth++;
          else if (ch == close) depth--;
          i++;
        }
      }
      return i;
    }
    while (i < s.length() && s.charAt(i) != ',' && s.charAt(i) != '}' && s.charAt(i) != ']' && !Character.isWhitespace(s.charAt(i))) {
      i++;
    }
    return i;
  }

  private static final WorkerLoop.Codec CODEC = new WorkerLoop.Codec() {
    @Override
    public WorkerLoop.Request decode(String line) {
      int requestId = 0;
      boolean hasId = false;
      boolean cancel = false;
      List<String> args = new ArrayList<>();
      int i = skipWs(line, 0) + 1;
      while (i < line.length()) {
        i = skipWs(line, i);
        if (line.charAt(i) == '}') break;
        if (line.charAt(i) == ',') {
          i++;
          continue;
        }
        int[] p = {i};
        String key = readString(line, p);
        i = skipWs(line, p[0]) + 1; // ':'
        i = skipWs(line, i);
        if (key.equals("requestId")) {
          int end = skipValue(line, i);
          requestId = Integer.parseInt(line.substring(i, end));
          hasId = true;
          i = end;
        } else if (key.equals("cancel")) {
          int end = skipValue(line, i);
          cancel = Boolean.parseBoolean(line.substring(i, end));
          i = end;
        } else if (key.equals("arguments")) {
          i++; // '['
          while (i < line.length()) {
            i = skipWs(line, i);
            if (line.charAt(i) == ']') {
              i++;
              break;
            }
            if (line.charAt(i) == ',') {
              i++;
              continue;
            }
            int[] ap = {i};
            args.add(readString(line, ap));
            i = ap[0];
          }
        } else {
          i = skipValue(line, i);
        }
      }
      return new WorkerLoop.Request(requestId, hasId, cancel, args);
    }

    @Override
    public String encode(int exitCode, String output, Integer requestId, boolean wasCancelled) {
      String escaped = output.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r");
      StringBuilder sb = new StringBuilder("{\"exitCode\":").append(exitCode).append(",\"output\":\"").append(escaped).append('"');
      if (requestId != null) sb.append(",\"requestId\":").append(requestId);
      if (wasCancelled) sb.append(",\"wasCancelled\":true");
      return sb.append('}').toString();
    }
  };

  public static void main(String[] args) throws Exception {
    for (String a : args) {
      if (a.equals("--persistent_worker")) {
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        WorkerLoop.serve(in, System.out, System.err, CODEC, AppVersionWorkerHarness::dispatch);
        return;
      }
    }
    List<String> expanded = new ArrayList<>();
    for (String a : args) {
      if (a.startsWith("@")) {
        expanded.addAll(Files.readAllLines(Paths.get(a.substring(1)), StandardCharsets.UTF_8));
      } else {
        expanded.add(a);
      }
    }
    System.exit(dispatch(expanded, System.err));
  }
}
