// Multiplex persistent-worker loop: reads requests on stdin, runs up to `maxConcurrent`
// requests in parallel on a bounded thread pool, isolates `System.out`/`System.err` per request
// thread via a ThreadLocal OutputStream (never letting library prints corrupt the stdout response
// stream), handles cancellation and `requestId == 0` singleplex fallback, and serializes responses
// on stdout. Pure JDK so unit tests run on any host without AGP libraries.
package rules_flutter.android;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

final class WorkerLoop {
  private WorkerLoop() {}

  static final class Request {
    final int requestId;
    final boolean hasRequestId;
    final boolean cancel;
    final List<String> arguments;

    Request(int requestId, boolean hasRequestId, boolean cancel, List<String> arguments) {
      this.requestId = requestId;
      this.hasRequestId = hasRequestId;
      this.cancel = cancel;
      this.arguments = arguments;
    }
  }

  interface Codec {
    Request decode(String line) throws Exception;

    String encode(int exitCode, String output, Integer requestId, boolean wasCancelled);
  }

  interface Handler {
    int run(List<String> args, PrintStream err) throws Exception;
  }

  private static final class ThreadLocalOutputStream extends OutputStream {
    private final ThreadLocal<PrintStream> target;
    private final PrintStream fallback;

    ThreadLocalOutputStream(ThreadLocal<PrintStream> target, PrintStream fallback) {
      this.target = target;
      this.fallback = fallback;
    }

    private PrintStream current() {
      PrintStream ps = target.get();
      return ps != null ? ps : fallback;
    }

    @Override
    public void write(int b) {
      current().write(b);
    }

    @Override
    public void write(byte[] b, int off, int len) {
      current().write(b, off, len);
    }

    @Override
    public void flush() {
      current().flush();
    }
  }

  private static final class InFlight {
    final Integer requestId;
    final AtomicBoolean cancelled = new AtomicBoolean(false);
    final AtomicBoolean answered = new AtomicBoolean(false);
    private Thread thread;

    InFlight(Integer requestId) {
      this.requestId = requestId;
    }

    synchronized void setThread(Thread t) {
      this.thread = t;
      if (cancelled.get()) t.interrupt();
    }

    synchronized void clearThread() {
      this.thread = null;
    }

    synchronized void cancel() {
      cancelled.set(true);
      if (thread != null) thread.interrupt();
    }

    boolean isCancelled() {
      return cancelled.get();
    }

    boolean markAnswered() {
      return answered.compareAndSet(false, true);
    }
  }

  static int defaultConcurrency() {
    return Math.max(4, Runtime.getRuntime().availableProcessors());
  }

  static void serve(BufferedReader in, PrintStream out, PrintStream err, Codec codec, Handler handler)
      throws IOException, InterruptedException {
    serve(in, out, err, defaultConcurrency(), codec, handler);
  }

  static void serve(BufferedReader in, PrintStream out, PrintStream err, int maxConcurrent, Codec codec, Handler handler)
      throws IOException, InterruptedException {
    PrintStream prevOut = System.out;
    PrintStream prevErr = System.err;
    ThreadLocal<PrintStream> requestOut = new ThreadLocal<>();
    // Unbound threads (e.g. shared D8/R8 pool threads) fall back to `err`, never `out`, so the
    // JSON response stream on stdout cannot be corrupted by unexpected prints.
    System.setOut(new PrintStream(new ThreadLocalOutputStream(requestOut, err), true, StandardCharsets.UTF_8));
    System.setErr(new PrintStream(new ThreadLocalOutputStream(requestOut, err), true, StandardCharsets.UTF_8));

    Object writeLock = new Object();
    ConcurrentHashMap<Integer, InFlight> inFlight = new ConcurrentHashMap<>();
    AtomicInteger nextThreadId = new AtomicInteger(1);
    ExecutorService executor = Executors.newFixedThreadPool(Math.max(1, maxConcurrent), r -> {
      Thread t = new Thread(r, "rdf-worker-" + nextThreadId.getAndIncrement());
      t.setDaemon(true);
      return t;
    });

    try {
      String line;
      while ((line = in.readLine()) != null) {
        if (line.isBlank()) continue;
        Request req;
        try {
          req = codec.decode(line);
        } catch (Throwable t) {
          err.println("worker: malformed request: " + t);
          continue;
        }
        if (req.cancel) {
          if (req.requestId != 0) {
            InFlight state = inFlight.remove(req.requestId);
            if (state != null && state.markAnswered()) {
              state.cancel();
              writeLine(writeLock, out, codec.encode(0, "", state.requestId, true));
            }
          }
          continue;
        }
        Integer wireId = req.hasRequestId ? req.requestId : null;
        InFlight state = new InFlight(wireId);
        if (req.requestId != 0) inFlight.put(req.requestId, state);
        executor.execute(() -> {
          if (state.isCancelled()) return;
          ByteArrayOutputStream buf = new ByteArrayOutputStream();
          PrintStream ps = new PrintStream(buf, true, StandardCharsets.UTF_8);
          state.setThread(Thread.currentThread());
          requestOut.set(ps);
          int code;
          try {
            code = handler.run(req.arguments, ps);
          } catch (Throwable t) {
            t.printStackTrace(ps);
            code = 1;
          } finally {
            requestOut.remove();
            state.clearThread();
            Thread.interrupted();
          }
          if (req.requestId != 0) inFlight.remove(req.requestId, state);
          if (state.markAnswered()) {
            ps.flush();
            writeLine(writeLock, out, codec.encode(code, buf.toString(StandardCharsets.UTF_8), state.requestId, false));
          }
        });
      }
    } finally {
      executor.shutdown();
      try {
        while (!executor.awaitTermination(1, TimeUnit.HOURS)) {}
      } catch (InterruptedException e) {
        executor.shutdownNow();
        Thread.currentThread().interrupt();
      } finally {
        System.setOut(prevOut);
        System.setErr(prevErr);
      }
    }
  }

  private static void writeLine(Object lock, PrintStream out, String line) {
    synchronized (lock) {
      out.println(line);
      out.flush();
    }
  }
}
