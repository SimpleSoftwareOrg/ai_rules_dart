# Shipping Dart servers and CLIs

This guide covers packaging a `dart_binary` into a multi-platform **container image** for servers (Cloud Run, Kubernetes, Fly.io) and into **downloadable archives** (`tar.gz`, `zip`, `SHA256SUMS`) for CLI releases.

> **Validation status**
>
> - **Verified on CI (`origin/main`):** cross-compiling `dart_binary` (`compile_mode = "exe"` and `"aot-snapshot"`) from one host to `linux_x64`, `linux_arm64`, `linux_riscv64`, and `linux_arm` via `platform_data` (`exe`) and `snapshot_data` (`aot-snapshot`) ([`e2e/cross_compile`](../e2e/cross_compile/)), and standalone `bin/` + `lib/` bundling with `dart_binary_bundle` ([`e2e/build_hooks`](../e2e/build_hooks/BUILD.bazel), [`README.md`](../README.md#ship-a-program)).
> - **Not built or run yet (`#553`):** building and booting a `rules_img` / `rules_oci` container image (planned `e2e/server_image`), pushing with `bazel run`, deploying to Cloud Run, generating `pkg_tar` / `pkg_zip` CLI archives, and running a macOS/Windows CI matrix. Unrun snippets below are explicitly labeled **(not run)**.

---

## Shipping a Dart server as a container image

### 1. Server requirements (`PORT`, binding, `SIGTERM`, TLS)

Container platforms such as Cloud Run pass the listening port in the `PORT` environment variable (default `8080`), expect the process to bind all interfaces (`0.0.0.0` / `InternetAddress.anyIPv4`), and send `SIGTERM` when draining an instance:

```dart
// bin/server.dart (not run standalone; excerpt for shelf + shelf_router)
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

Future<void> main() async {
  final port = int.parse(Platform.environment['PORT'] ?? '8080');
  final router = Router()
    ..get('/healthz', (Request _) => Response.ok('ok\n'))
    ..get('/hello/<name>', (Request _, String name) => Response.ok('Hello, $name!\n'));

  final handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(router.call);

  final server = await shelf_io.serve(
    handler,
    InternetAddress.anyIPv4,
    port,
  );
  stdout.writeln('Listening on http://${server.address.host}:${server.port}');

  Future<void> shutdown(ProcessSignal signal) async {
    stderr.writeln('Received $signal; draining connections...');
    await server.close();
    exit(0);
  }

  ProcessSignal.sigterm.watch().listen(shutdown);
  ProcessSignal.sigint.watch().listen(shutdown);
}
```

Write a normal `dart_test` against `InternetAddress.loopbackIPv4` with port `0` (`server.port`) so `bazel test //...` exercises routes and status codes without needing a container runtime:

```dart
// test/server_test.dart (not run)
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

void main() {
  test('returns 200 on /healthz', () async {
    final server = await shelf_io.serve(
      (Request req) => req.url.path == 'healthz'
          ? Response.ok('ok\n')
          : Response.notFound('not found'),
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));

    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.get('127.0.0.1', server.port, '/healthz');
    final resp = await req.close();
    expect(resp.statusCode, HttpStatus.ok);
    expect(await utf8.decoder.bind(resp).join(), 'ok\n');
  });
}
```

### 2. Why Alpine fails, why distroless works (`glibc`, CA certs, non-root)

| Base image                              | Why it fails or works                                                                                                                                                                                                                                                             |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `alpine:*`                              | **Fails.** Dart AOT `exe` binaries dynamically link **glibc** (`/lib/x86_64-linux-gnu/libc.so.6`, `/lib64/ld-linux-x86-64.so.2`, etc.). Alpine uses **musl**, so launching the binary fails with `not found` or missing symbol relocation errors.                                 |
| `scratch`                               | **Incomplete.** Has glibc only if you manually extract `/runtime/` shared libraries, and has **no CA certificates** (outbound HTTPS requests fail TLS verification) and no `/etc/passwd` entries.                                                                                 |
| `gcr.io/distroless/cc-debian12:nonroot` | **Recommended.** Includes glibc, `libstdc++`/`libgcc`, system root CA certificates (`/etc/ssl/certs/ca-certificates.crt`) for HTTPS clients, and runs as non-root UID/GID `65532` (`nonroot`) with no shell or package manager. Use `:debug-nonroot` only during local debugging. |

Always run the container as non-root (`:nonroot` on distroless) and copy/pin an explicit digest on the base image in `MODULE.bazel` so builds are hermetic and repeatable.

### 3. Building a multi-architecture image with `rules_img`

Use [`rules_img`](https://github.com/bazel-contrib/rules_img) (`image_manifest`, `image_index`, `image_push`). [`rules_oci`](https://github.com/bazel-contrib/rules_oci) also works, though its upstream README marks it as in maintenance mode.

Because `dart_binary` in `exe` mode cross-compiles to both `linux/amd64` and `linux/arm64` from one Linux or macOS host (matching the Linux platforms proven in [`e2e/cross_compile`](../e2e/cross_compile/)), a single host can produce a multi-architecture OCI image index with `rules_img`. The example below illustrates configuring `image_index(platforms = ...)` to transition both the base image (`@distroless_cc//:image`) and `:server`; check exact rule/attribute names against the `rules_img` version you pin (not yet verified by a build in this repository):

```starlark
# MODULE.bazel (not run — pin versions/digests from BCR and your registry)
bazel_dep(name = "ai_rules_dart", version = "<version>", repo_name = "rules_dart")
bazel_dep(name = "platforms", version = "1.1.0")
bazel_dep(name = "rules_img", version = "<version>")

pull = use_repo_rule("@rules_img//img:pull.bzl", "pull")
pull(
    name = "distroless_cc",
    digest = "sha256:<pinned-multiarch-index-digest>",
    registry = "gcr.io",
    repository = "distroless/cc-debian12",
    tag = "nonroot",
)
```

```starlark
# BUILD.bazel (not run)
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_test")
load("@rules_img//img:image.bzl", "image_index", "image_manifest")
load("@rules_img//img:layer.bzl", "image_layer")
load("@rules_img//img:push.bzl", "image_push")

platform(
    name = "linux_amd64",
    constraint_values = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
)

platform(
    name = "linux_arm64",
    constraint_values = ["@platforms//os:linux", "@platforms//cpu:aarch64"],
)

dart_binary(
    name = "server",
    compile_mode = "exe",
    main = "bin/server.dart",
    deps = [
        "@pub_deps//:shelf",
        "@pub_deps//:shelf_router",
    ],
)

dart_test(
    name = "server_test",
    main = "test/server_test.dart",
    deps = [
        "@pub_deps//:shelf",
        "@pub_deps//:test",
    ],
)

image_layer(
    name = "layer",
    srcs = {"/app/server": ":server"},
)

image_manifest(
    name = "image_linux",
    base = "@distroless_cc//:image",
    entrypoint = ["/app/server"],
    layers = [":layer"],
)

image_index(
    name = "image",
    manifests = [":image_linux"],
    platforms = [
        ":linux_amd64",
        ":linux_arm64",
    ],
)

image_push(
    name = "push_image",
    image = ":image",
    registry = "us-central1-docker.pkg.dev",
    repository = "my-project/my-repo/server",
)
```

> **Reproducible digests:** `rules_dart`'s front end uses the `org-dartlang-root` filesystem scheme so source paths do not depend on the sandbox directory, and unstamped container layers should avoid timestamps; confirm digest reproducibility for your pinned `rules_img` version in CI by building `//:image` twice without changing sources and comparing the OCI manifest digest (tracked in `#553`).

### 4. Pushing and running on Cloud Run

Push directly from Bazel (credentials stay in your container credential helper / CI workload identity, never in `BUILD.bazel`):

```sh
# (not run)
bazel run //:push_image -- --tag v1.0.0
```

Deploy the pushed tag to Cloud Run in one command (after `gcloud auth configure-docker <REGION>-docker.pkg.dev`):

```sh
# (not run)
gcloud run deploy my-service \
  --image <REGION>-docker.pkg.dev/<PROJECT>/<REPO>/server:v1.0.0 \
  --platform managed \
  --region <REGION> \
  --allow-unauthenticated
```

---

## Shipping a Dart CLI as downloadable archives

Dart cross-compiles `exe` and `aot-snapshot` binaries **only to Linux targets** (`linux_x64`, `linux_arm64`, `linux_riscv64`, `linux_arm` — see [`e2e/cross_compile`](../e2e/cross_compile/)):

- **All Linux archives build from one host** (Linux or macOS) via `--platforms=//:linux_<arch>` + `pkg_tar` (`rules_pkg`).
- **macOS and Windows archives must build on native macOS and Windows hosts** in a CI matrix because Dart has no Linux-to-macOS or Linux-to-Windows `gen_snapshot` cross-compiler.

### 1. All Linux `.tar.gz` archives from one host

Match the four `@platforms` definitions from [`e2e/cross_compile/BUILD.bazel`](../e2e/cross_compile/BUILD.bazel) (note `@platforms//cpu:armv7` — `@platforms//cpu:arm` is an alias for `aarch32` and will not match `rules_dart`'s `linux_arm` toolchain). Building `//:mycli_tar` directly under `--platforms=//:linux_<arch>` packages the binary under its target name (`bin/mycli`) without needing `platform_data` or path remapping:

```starlark
# BUILD.bazel (not run; platforms verified in e2e/cross_compile)
load("@rules_dart//dart:defs.bzl", "dart_binary")
load("@rules_pkg//pkg:tar.bzl", "pkg_tar")
load("@rules_pkg//pkg:zip.bzl", "pkg_zip")

_LINUX_CPUS = {
    "linux_amd64": "@platforms//cpu:x86_64",
    "linux_arm64": "@platforms//cpu:aarch64",
    "linux_riscv64": "@platforms//cpu:riscv64",
    "linux_armv7": "@platforms//cpu:armv7",
}

[platform(
    name = name,
    constraint_values = ["@platforms//os:linux", cpu],
) for name, cpu in _LINUX_CPUS.items()]

dart_binary(
    name = "mycli",
    compile_mode = "exe",
    main = "bin/mycli.dart",
)

pkg_tar(
    name = "mycli_tar",
    srcs = [":mycli"],
    extension = "tar.gz",
    mode = "0755",
    package_dir = "bin",
)

pkg_zip(
    name = "mycli_zip",
    srcs = [":mycli"],
    mode = "0755",
    package_dir = "bin",
)
```

Build every Linux archive from one host:

```sh
# (not run)
mkdir -p dist
for arch in linux_amd64 linux_arm64 linux_riscv64 linux_armv7; do
  bazel build -c opt "--platforms=//:$arch" //:mycli_tar
  cp bazel-bin/mycli_tar.tar.gz "dist/mycli-$arch.tar.gz"
done
```

### 2. macOS, Windows, and `SHA256SUMS` in a CI matrix

Run macOS (`macos-15` / `macos-latest` building `//:mycli_tar` for `darwin_arm64`, or x86_64 runner if shipping x64) and Windows (`windows-latest` building `//:mycli_zip` with `mycli.exe`) in a CI matrix, upload each platform's archives with `actions/upload-artifact@v4`, and emit `SHA256SUMS` before attaching to the release:

```yaml
# .github/workflows/release.yml excerpt (not run)
jobs:
  linux:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - run: |
          mkdir -p dist
          for arch in linux_amd64 linux_arm64 linux_riscv64 linux_armv7; do
            bazel build -c opt "--platforms=//:$arch" //:mycli_tar
            cp bazel-bin/mycli_tar.tar.gz "dist/mycli-$arch.tar.gz"
          done
      - uses: actions/upload-artifact@v4
        with:
          name: dist-linux
          path: dist/*.tar.gz

  macos:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
      - run: |
          mkdir -p dist
          bazel build -c opt //:mycli_tar
          cp bazel-bin/mycli_tar.tar.gz dist/mycli-darwin_arm64.tar.gz
      - uses: actions/upload-artifact@v4
        with:
          name: dist-macos
          path: dist/*.tar.gz

  windows:
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@v4
      - shell: bash
        run: |
          mkdir -p dist
          bazel build -c opt //:mycli_zip
          cp bazel-bin/mycli_zip.zip dist/mycli-windows_amd64.zip
      - uses: actions/upload-artifact@v4
        with:
          name: dist-windows
          path: dist/*.zip

  checksums:
    needs: [linux, macos, windows]
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/download-artifact@v4
        with:
          path: dist
          merge-multiple: true
      - run: |
          cd dist
          sha256sum *.tar.gz *.zip > SHA256SUMS
```

---

## Programs with native libraries (`dart_binary_bundle`)

A standalone `dart_binary` in `exe` mode works alone only when it uses pure Dart (or SDK standard libraries). Once any dependency brings a build hook (`hook/build.dart`) or `dart_code_asset` (for example `sqlite3` or `webcrypto`), those `.so` / `.dylib` / `.dll` files live in Bazel runfiles and copying the executable out of `bazel-bin/` fails at runtime.

Package those targets with `dart_binary_bundle` (added by `#552` in `@rules_dart//dart:defs.bzl`):

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_binary_bundle")

dart_binary(
    name = "app",
    compile_mode = "exe",
    main = "bin/app.dart",
    deps = ["@pub_deps//:sqlite3"],
)

dart_binary_bundle(
    name = "app_bundle",
    binary = ":app",
    include_data = True,  # optional: copies `data` files under share/
)
```

`bazel build //:app_bundle` outputs a standalone directory containing:

- `bin/<app>` (or `bin/<app>.exe` on Windows), recompiled when native assets are present so they resolve relative paths in `../lib/<file>` (for `compile_mode = "aot-snapshot"`, `bin/` holds `<app>.aot` and the matching `dartaotruntime`, plus sibling loader DLLs on Windows),
- `lib/<libraries>` (every bundled `.so`, `.dylib`, or `.dll`; omitted when there are no bundled native libraries), and
- `share/<files>` (when `include_data = True`).

Copy the entire `app_bundle/` directory into your container layer (`/app/`) or `pkg_tar` / `pkg_zip` CLI archive (`bin/` executable bit preserved).

> **Cross-compiling with native libraries:** `dart_binary_bundle` outputs a directory (`DefaultInfo`), not an `executable = True` target, so `platform_data` cannot transition it directly. Build per target platform with `--platforms=//:linux_arm64` (or use a custom platform transition rule), and ensure a matching target C/C++ cross-toolchain is registered for any C build hooks (`hook/build.dart`) or `cc_shared_library` targets bound by `dart_code_asset`.

---

## Framework and ecosystem status

| Framework / ecosystem        | Status in `rules_dart`                                                                                                                                             | Notes                                                                                                        |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ |
| **`shelf` / `shelf_router`** | **Works**                                                                                                                                                          | Pure Dart HTTP server; builds directly with `dart_binary` + `dart_test` and supports `PORT` + `SIGTERM`.     |
| **Dart Frog**                | **Waiting on [`#639`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/639)**                                                                             | Tracked under `#639`; not yet supported or verified as a worked example in `rules_dart`.                     |
| **Serverpod**                | **Waiting on [`#639`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/639) and [`#630`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/630)** | Tracked under `#639` and `#630`; not yet supported or verified as a worked example in `rules_dart`.          |
| **gRPC (`package:grpc`)**    | **Waiting on [`#630`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/630)**                                                                             | Tracked under `#630`; `.proto` codegen (`dart_proto_library` in `rules_dart_proto`) is outside `rules_dart`. |
