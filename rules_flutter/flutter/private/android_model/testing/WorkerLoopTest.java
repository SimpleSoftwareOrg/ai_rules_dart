// Tests the multiplex worker loop (`WorkerLoop`) on any host: requestId round-trip, true
// concurrent execution in flight, per-request System.out/System.err/err isolation, error and
// exception isolation, singleplex (requestId == 0) fallback, cancellation, and malformed lines.
package rules_flutter.android;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.PipedReader;
import java.io.PipedWriter;
import java.io.PrintStream;
import java.io.PrintWriter;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

public final class WorkerLoopTest {
  private static final List<String> failures = Collections.synchronizedList(new ArrayList<>());

  private static void check(boolean ok, String message) {
    if (!ok) failures.add(message);
  }

  private static final class WireResponse {
    final int exitCode;
    final String output;
    final Integer requestId;
    final boolean wasCancelled;

    WireResponse(int exitCode, String output, Integer requestId, boolean wasCancelled) {
      this.exitCode = exitCode;
      this.output = output;
      this.requestId = requestId;
      this.wasCancelled = wasCancelled;
    }

    @Override
    public String toString() {
      return "WireResponse[id=" + requestId + ", exit=" + exitCode + ", cancelled=" + wasCancelled + ", output=" + output + "]";
    }
  }

  /** Simple line-based test codec: `id|hasId|cancel|arg1,arg2,...` -> `id|exitCode|wasCancelled|escapedOutput`. */
  private static final WorkerLoop.Codec TEST_CODEC = new WorkerLoop.Codec() {
    @Override
    public WorkerLoop.Request decode(String line) {
      String[] parts = line.split("\\|", 4);
      if (parts.length != 4) throw new IllegalArgumentException("bad frame: " + line);
      int id = Integer.parseInt(parts[0]);
      boolean hasId = Boolean.parseBoolean(parts[1]);
      boolean cancel = Boolean.parseBoolean(parts[2]);
      List<String> args = parts[3].isEmpty() ? List.of() : List.of(parts[3].split(","));
      return new WorkerLoop.Request(id, hasId, cancel, args);
    }

    @Override
    public String encode(int exitCode, String output, Integer requestId, boolean wasCancelled) {
      String escaped = output.replace("\\", "\\\\").replace("\n", "\\n").replace("|", "\\p");
      return (requestId == null ? "null" : requestId) + "|" + exitCode + "|" + wasCancelled + "|" + escaped;
    }
  };

  private static WireResponse parseResponse(String line) {
    String[] parts = line.split("\\|", 4);
    if (parts.length != 4) throw new AssertionError("bad response line: " + line);
    Integer id = parts[0].equals("null") ? null : Integer.valueOf(parts[0]);
    int exitCode = Integer.parseInt(parts[1]);
    boolean cancelled = Boolean.parseBoolean(parts[2]);
    String output = parts[3].replace("\\n", "\n").replace("\\p", "|").replace("\\\\", "\\");
    return new WireResponse(exitCode, output, id, cancelled);
  }

  private static Map<Integer, WireResponse> byId(String stdout) {
    Map<Integer, WireResponse> out = new ConcurrentHashMap<>();
    for (String line : stdout.split("\n")) {
      if (line.isBlank()) continue;
      WireResponse r = parseResponse(line);
      if (out.put(r.requestId == null ? -999 : r.requestId, r) != null) {
        failures.add("duplicate response for requestId " + r.requestId + ": " + stdout);
      }
    }
    return out;
  }

  private static void concurrentRoundTripAndIsolation() throws Exception {
    CountDownLatch inFlight = new CountDownLatch(2);
    CyclicBarrier barrier = new CyclicBarrier(2);
    String input = String.join("\n",
        "101|true|false|alpha",
        "102|true|false|beta",
        "103|true|false|fail",
        "104|true|false|throw",
        "105|true|false|ok");
    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    PrintStream out = new PrintStream(outBuf, true, StandardCharsets.UTF_8);
    PrintStream err = new PrintStream(errBuf, true, StandardCharsets.UTF_8);

    WorkerLoop.serve(new BufferedReader(new StringReader(input)), out, err, 4, TEST_CODEC, (args, reqErr) -> {
      String cmd = args.get(0);
      if (cmd.equals("alpha") || cmd.equals("beta")) {
        inFlight.countDown();
        if (!inFlight.await(5, TimeUnit.SECONDS)) {
          throw new AssertionError("requests did not run concurrently");
        }
        for (int i = 0; i < 5; i++) {
          barrier.await(5, TimeUnit.SECONDS);
          System.out.println(cmd + "-stdout-" + i);
          System.err.println(cmd + "-stderr-" + i);
          reqErr.println(cmd + "-err-" + i);
        }
        return 0;
      }
      if (cmd.equals("fail")) {
        reqErr.println("bad args");
        return 2;
      }
      if (cmd.equals("throw")) {
        throw new IllegalStateException("boom");
      }
      reqErr.println("after-errors");
      return 0;
    });

    Map<Integer, WireResponse> got = byId(outBuf.toString(StandardCharsets.UTF_8));
    check(got.size() == 5, "expected 5 responses, got " + got);

    WireResponse alpha = got.get(101);
    WireResponse beta = got.get(102);
    check(alpha != null && alpha.exitCode == 0, "alpha failed: " + alpha);
    check(beta != null && beta.exitCode == 0, "beta failed: " + beta);
    for (int i = 0; i < 5; i++) {
      check(alpha.output.contains("alpha-stdout-" + i) && alpha.output.contains("alpha-stderr-" + i) && alpha.output.contains("alpha-err-" + i),
          "alpha missing output " + i + ": " + alpha.output);
      check(!alpha.output.contains("beta-"), "alpha leaked beta output: " + alpha.output);
      check(beta.output.contains("beta-stdout-" + i) && beta.output.contains("beta-stderr-" + i) && beta.output.contains("beta-err-" + i),
          "beta missing output " + i + ": " + beta.output);
      check(!beta.output.contains("alpha-"), "beta leaked alpha output: " + beta.output);
    }

    WireResponse fail = got.get(103);
    check(fail != null && fail.exitCode == 2 && fail.output.contains("bad args"), "fail response: " + fail);

    WireResponse boom = got.get(104);
    check(boom != null && boom.exitCode == 1 && boom.output.contains("boom"), "exception response: " + boom);

    WireResponse ok = got.get(105);
    check(ok != null && ok.exitCode == 0 && ok.output.contains("after-errors"), "post-error response: " + ok);
  }

  private static void singleplexAndMalformedResilience() throws Exception {
    String input = String.join("\n",
        "",
        "not-a-valid-frame",
        "0|false|false|no-id",
        "0|true|false|zero-id");
    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    WorkerLoop.serve(new BufferedReader(new StringReader(input)),
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        2,
        TEST_CODEC,
        (args, reqErr) -> {
          reqErr.println("ran:" + args.get(0));
          return 0;
        });

    List<WireResponse> responses = new ArrayList<>();
    for (String line : outBuf.toString(StandardCharsets.UTF_8).split("\n")) {
      if (!line.isBlank()) responses.add(parseResponse(line));
    }
    check(responses.size() == 2, "expected 2 singleplex responses, got " + responses);
    WireResponse noId = responses.stream()
        .filter(r -> r.requestId == null && r.output.contains("ran:no-id"))
        .findFirst()
        .orElse(null);
    WireResponse zeroId = responses.stream()
        .filter(r -> Integer.valueOf(0).equals(r.requestId) && r.output.contains("ran:zero-id"))
        .findFirst()
        .orElse(null);
    check(noId != null && noId.exitCode == 0 && !noId.wasCancelled,
        "absent requestId response missing or failed: " + responses);
    check(zeroId != null && zeroId.exitCode == 0 && !zeroId.wasCancelled,
        "requestId 0 response missing or failed: " + responses);
    check(errBuf.toString(StandardCharsets.UTF_8).contains("malformed"),
        "malformed frame should log to fallback err: " + errBuf);
  }

  private static void cancellationAndThreadReuse() throws Exception {
    PipedWriter pw = new PipedWriter();
    PipedReader pr = new PipedReader(pw);
    PrintWriter inWriter = new PrintWriter(pw, true);

    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    CountDownLatch started = new CountDownLatch(1);
    CountDownLatch interrupted = new CountDownLatch(1);
    AtomicInteger interruptedAfterReuse = new AtomicInteger(-1);

    Thread worker = new Thread(() -> {
      try {
        WorkerLoop.serve(new BufferedReader(pr),
            new PrintStream(outBuf, true, StandardCharsets.UTF_8),
            new PrintStream(errBuf, true, StandardCharsets.UTF_8),
            1, // single thread pool so next request reuses the exact interrupted thread
            TEST_CODEC,
            (args, reqErr) -> {
              if (args.get(0).equals("block")) {
                started.countDown();
                try {
                  Thread.sleep(10_000);
                } catch (InterruptedException e) {
                  interrupted.countDown();
                  return 0;
                }
                return 0;
              }
              interruptedAfterReuse.set(Thread.currentThread().isInterrupted() ? 1 : 0);
              reqErr.println("reused-clean");
              return 0;
            });
      } catch (Exception e) {
        failures.add("worker threw: " + e);
      }
    });
    worker.start();

    inWriter.println("201|true|false|block");
    check(started.await(5, TimeUnit.SECONDS), "blocked request started");
    inWriter.println("201|true|true|");
    check(interrupted.await(5, TimeUnit.SECONDS), "blocked request interrupted on cancel");
    inWriter.println("202|true|false|next");
    inWriter.close();
    worker.join(5_000);
    check(!worker.isAlive(), "worker exited cleanly on EOF");

    Map<Integer, WireResponse> got = byId(outBuf.toString(StandardCharsets.UTF_8));
    check(got.size() == 2, "expected 2 responses (cancelled + next), got " + got);
    WireResponse cancelled = got.get(201);
    check(cancelled != null && cancelled.wasCancelled && cancelled.exitCode == 0, "cancel response: " + cancelled);
    WireResponse next = got.get(202);
    check(next != null && next.exitCode == 0 && !next.wasCancelled && next.output.contains("reused-clean"),
        "next response: " + next);
    check(interruptedAfterReuse.get() == 0, "pooled thread interrupt flag must be cleared before reuse");
  }

  public static void main(String[] args) throws Exception {
    PrintStream origOut = System.out;
    PrintStream origErr = System.err;
    concurrentRoundTripAndIsolation();
    singleplexAndMalformedResilience();
    cancellationAndThreadReuse();
    check(System.out == origOut && System.err == origErr, "WorkerLoop.serve must restore System.out and System.err");
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok");
  }
}
