// The build-side tool of the Android model: every action that runs one of AGP's own libraries (D8 and
// L8 from R8, the manifest merger, the R class writer, the APK signer) goes through this program, as a
// one-shot process or as a Bazel multiplexed persistent worker (JSON protocol), so that an edit pays
// no JVM start and packaging actions run concurrently inside one JVM pool.
//
//   AndroidTool --persistent_worker        worker mode: one JSON request per line on stdin
//   AndroidTool <command> <arguments>      one shot; `@file` arguments are read as one argument per line
//
// The libraries come from the pin file (`tool_classpaths`), at the versions the stock build uses.
package rules_flutter.android;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;

public final class AndroidTool {
  private static final Gson GSON = new Gson();

  private static final WorkerLoop.Codec JSON_CODEC = new WorkerLoop.Codec() {
    @Override
    public WorkerLoop.Request decode(String line) {
      JsonObject req = GSON.fromJson(line, JsonObject.class);
      if (req == null) throw new IllegalArgumentException("null JSON request");
      boolean hasId = req.has("requestId") && !req.get("requestId").isJsonNull();
      int requestId = hasId ? req.get("requestId").getAsInt() : 0;
      boolean cancel = req.has("cancel") && !req.get("cancel").isJsonNull() && req.get("cancel").getAsBoolean();
      List<String> args = new ArrayList<>();
      JsonArray arr = req.getAsJsonArray("arguments");
      if (arr != null) for (JsonElement e : arr) args.add(e.getAsString());
      return new WorkerLoop.Request(requestId, hasId, cancel, args);
    }

    @Override
    public String encode(int exitCode, String output, Integer requestId, boolean wasCancelled) {
      JsonObject resp = new JsonObject();
      resp.addProperty("exitCode", exitCode);
      resp.addProperty("output", output);
      if (requestId != null) resp.addProperty("requestId", requestId);
      if (wasCancelled) resp.addProperty("wasCancelled", true);
      return GSON.toJson(resp);
    }
  };
  /**
   * Sets a boolean option of an R8 or D8 builder when this R8 release has the setter, and says whether
   * it did. The tools compile against the libraries of the Android Gradle plugin the pin names, and the
   * R8 of plugin 8 lacks setters that plugin 9's has (`setEnableVerboseSyntheticNames`): a call written
   * against the newer API would not compile for an app on the older plugin. Only a missing setter is
   * skipped; a setter that throws fails the command.
   */
  static boolean optionalSetter(Object builder, String name, boolean value) {
    java.lang.reflect.Method m;
    try {
      m = builder.getClass().getMethod(name, boolean.class);
    } catch (NoSuchMethodException e) {
      return false;
    }
    try {
      m.invoke(builder, value);
    } catch (ReflectiveOperationException e) {
      Throwable why = e.getCause() != null ? e.getCause() : e;
      throw new IllegalStateException("R8 builder " + builder.getClass().getName() + "." + name + " failed: " + why, why);
    }
    return true;
  }

  /** Arguments of one command (see {@link ToolArgs}); the name every command reads them by. */
  static final class Args extends ToolArgs {
    Args(List<String> args, List<String> booleans) {
      super(args, booleans);
    }
  }

  public static void main(String[] args) throws Exception {
    boolean worker = false;
    for (String a : args) {
      if (a.equals("--persistent_worker")) worker = true;
    }
    if (!worker) {
      System.exit(run(expand(List.of(args)), System.err));
    }
    BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
    serveWorker(in, System.out, System.err);
  }

  static void serveWorker(BufferedReader in, PrintStream out, PrintStream err) throws Exception {
    WorkerLoop.serve(in, out, err, JSON_CODEC, AndroidTool::run);
  }

  private static List<String> expand(List<String> args) throws Exception {
    List<String> out = new ArrayList<>();
    for (String a : args) {
      if (a.startsWith("@")) {
        out.addAll(Files.readAllLines(Paths.get(a.substring(1)), StandardCharsets.UTF_8));
      } else {
        out.add(a);
      }
    }
    return out;
  }

  static int run(List<String> args, PrintStream err) {
    String tool = args.isEmpty() ? "" : args.get(0);
    List<String> rest = args.subList(Math.min(1, args.size()), args.size());
    try {
      switch (tool) {
        case "dex": Dexing.dex(rest, err); return 0;
        case "dexmerge": Dexing.merge(rest, err); return 0;
        case "globals-dex": Dexing.globalsDex(rest, err); return 0;
        case "l8desugar": Dexing.l8Desugar(rest, err); return 0;
        case "l8trace": Dexing.l8Trace(rest, err); return 0;
        case "l8": Dexing.l8(rest, err); return 0;
        case "r8": return Release.r8(rest, err);
        case "artprofile": return Release.artProfile(rest, err);
        case "bundle": return Bundle.run(rest, err);
        case "manifest": return Resources.manifest(rest, err);
        case "appversion": return AppVersion.resolve(rest, err);
        case "versiontext": return AppVersion.text(rest, err);
        case "rescompile": return Resources.rescompile(rest, err);
        case "symbols": Resources.symbols(rest, err); return 0;
        case "crashlyticsid": return Crashlytics.id(rest, err);
        case "rjar": Resources.rjar(rest); return 0;
        case "pack": Apk.pack(rest); return 0;
        case "zip": Apk.zip(rest); return 0;
        case "pincheck": return PinCheck.run(rest, err);
        case "cmake": return Cmake.run(rest, err);
        case "gradle-aar": return GradleAar.run(rest, err);
        case "aarparts": return Aar.parts(rest, err);
        case "strip": return Apk.strip(rest, err);
        case "nativeassets": return Apk.nativeAssets(rest, err);
        case "nativedir": return Apk.nativeDir(rest, err);
        case "nativesymbols": return Apk.nativeSymbols(rest, err);
        case "pagesize": return PageSize.run(rest, err);
        case "dependencies": Bundle.dependencies(rest); return 0;
        default:
          err.println("unknown command " + tool);
          return 2;
      }
    } catch (Throwable t) {
      err.println(tool + " failed: " + t);
      for (Throwable c = t.getCause(); c != null; c = c.getCause()) err.println("  cause: " + c);
      if (System.getenv("RDF_ANDROID_TOOL_TRACE") != null) t.printStackTrace(err);
      return 1;
    }
  }
}
