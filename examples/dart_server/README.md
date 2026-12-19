# Dart server example

A standalone HTTP server workspace built with `ai_rules_dart` (`@rules_dart`). Copy this folder outside the repository and build with only Bazel installed.

## What it shows

- A `shelf` + `shelf_router` library (`//:routes`) shared by the server entrypoint (`bin/server.dart`) and tests (`test/server_test.dart`).
- An AOT-compiled executable server (`//:server`, `compile_mode = "exe"`), listening on `$PORT` (default `8080`) with `SIGTERM` / `SIGINT` shutdown.
- A loopback HTTP unit test (`//:server_test`) with `dart analyze` and `dart format` enforced via `.bazelrc`.
- A multi-architecture OCI container image (`//:image` for `linux/amd64` and `linux/arm64`) on `gcr.io/distroless/cc-debian12:nonroot` using `rules_img`, plus `//:push_image`.

## Commands

```sh
# Run unit tests, static analysis, and format checks
bazel test //...

# Build the native server binary
bazel build -c opt //:server

# Build the multi-arch container image (linux/amd64 + linux/arm64)
bazel build -c opt //:image

# Run the server locally on port 8080
PORT=8080 bazel run -c opt //:server
```

## What to change first

1. Edit `lib/routes.dart` and `test/server_test.dart` for your API endpoints.
2. Add pub dependencies in `pubspec.yaml` and regenerate `pubspec.lock`:
   ```sh
   bazel run @rules_dart//dart -- pub get
   ```
3. Set `registry` and `repository` on `push_image` in `BUILD.bazel` before running `bazel run -c opt //:push_image -- --tag v1.0.0`.
4. See [`rules_dart/docs/shipping.md`](../../rules_dart/docs/shipping.md) for TLS, Cloud Run, and CLI release archive recipes.
