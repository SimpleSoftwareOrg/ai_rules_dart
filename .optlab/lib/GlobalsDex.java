// GlobalsDex.java: D8 over a globals file of R8's GlobalSyntheticsGenerator, through the API (the D8 command line splits a
// .zip given to --globals into its entries, and an entry alone has no content kind). Run as a single-file program:
//   java -cp r8.jar GlobalsDex.java OUT_DIR WAY MODE MIN_API ANDROID_JAR GLOBALS [PROGRAM_DEX...]
// WAY: file     = D8Command.Builder.addGlobalSyntheticsFiles(path), the path not ending in .zip (as Dexing.merge does with
//                 its .globals files: the whole file is one resource);
//      provider = addGlobalSyntheticsResourceProviders with a provider of the whole file's bytes.
// MODE: debug | release | debug-nock (debug mode, no class checksums; debug sets them, as Dexing.merge does). Settings otherwise those of Dexing.merge (RdfDexMerge): desugaring off, class checksums in
// debug, min API max(21, MIN_API), android.jar as library, not intermediate, indexed dex output.
import com.android.tools.r8.CompilationMode;
import com.android.tools.r8.D8;
import com.android.tools.r8.D8Command;
import com.android.tools.r8.GlobalSyntheticsResourceProvider;
import com.android.tools.r8.OutputMode;
import com.android.tools.r8.ResourceException;
import com.android.tools.r8.origin.Origin;
import com.android.tools.r8.origin.PathOrigin;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;

public class GlobalsDex {
  public static void main(String[] args) throws Exception {
    Path out = Paths.get(args[0]);
    String way = args[1];
    boolean debug = args[2].startsWith("debug");
    boolean checksums = args[2].equals("debug");
    int minApi = Integer.parseInt(args[3]);
    Path lib = Paths.get(args[4]);
    Path globals = Paths.get(args[5]);
    Files.createDirectories(out);
    D8Command.Builder b = D8Command.builder();
    if (way.equals("file")) {
      b.addGlobalSyntheticsFiles(globals);
    } else {
      b.addGlobalSyntheticsResourceProviders(new GlobalSyntheticsResourceProvider() {
        @Override
        public Origin getOrigin() {
          return new PathOrigin(globals);
        }

        @Override
        public InputStream getByteStream() throws ResourceException {
          try {
            return Files.newInputStream(globals);
          } catch (IOException e) {
            throw new ResourceException(getOrigin(), e);
          }
        }
      });
    }
    for (int i = 6; i < args.length; i++) b.addProgramFiles(Paths.get(args[i]));
    b.setDisableDesugaring(true);
    b.setIncludeClassesChecksum(checksums);
    b.addLibraryFiles(lib);
    b.setMinApiLevel(Math.max(21, minApi));
    b.setMode(debug ? CompilationMode.DEBUG : CompilationMode.RELEASE);
    b.setIntermediate(false);
    b.setOutput(out, OutputMode.DexIndexed);
    D8.run(b.build());
    System.out.println("GlobalsDex " + way + " " + args[2] + ": wrote " + out);
  }
}
