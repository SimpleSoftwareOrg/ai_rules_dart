# macOS notarization and DMG distribution

After signing your macOS `.app` bundle with a **Developer ID Application**
certificate, the Hardened Runtime (`--options=runtime`), and a secure
timestamp (`--timestamp`), use `flutter_macos_notarize` to notarize and staple
it via Apple's `xcrun notarytool` and `xcrun stapler`.

> **Validation status.** Local pre-upload `codesign -dvvv` checks, `--dry-run`,
> `notarytool` submission/rejection logging, and `stapler` invocation ordering
> are verified in Linux unit tests using stubbed macOS tools, while live Apple
> Developer ID notarization, `xcrun stapler staple`, and `spctl -a -vv`
> acceptance have **not yet been run on a macOS host with a live Developer ID
> certificate**.

## One-time keychain profile setup

`flutter_macos_notarize` accepts **only** a `--keychain-profile` name (never
passwords, Apple IDs, or API keys as attributes, flags, or build-action
environment variables). Create the keychain profile once on your Mac (or CI
keychain) using `xcrun notarytool store-credentials`:

```sh
xcrun notarytool store-credentials my-profile \
  --apple-id "dev@example.com" \
  --team-id "TEAMID1234" \
  --password "<app-specific-password>"
```

## Declare and run `flutter_macos_notarize`

```starlark
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app", "flutter_macos_notarize")

flutter_macos_app(
    name = "app_macos_release",
    application = ":app",
    bundle_id = "com.example.myapp",
    codesignopts = [
        "--options=runtime",
        "--timestamp",
    ],
)

flutter_macos_notarize(
    name = "notarize",
    app = ":app_macos_release",
)
```

Verify the bundle locally before uploading (`--dry-run` runs all nested
`codesign -dvvv` checks and prints the commands it would run):

```sh
bazel run -c opt //:notarize -- --dry-run
```

An archive is refused when a link in it leads out of the app, a name appears
twice or has unsafe characters, or it does not hold exactly one app. Extended
attributes and files beside the app are left out, and a line says so: Finder
data, tags, resource forks and the quarantine flag are not kept. An archive
that keeps the signature of a file in extended attributes is refused.

Then notarize, staple, and write the stapled `.app` and `.zip` to `dist/`:

```sh
bazel run -c opt //:notarize -- \
  --keychain-profile my-profile \
  --output dist/
```

Verify Gatekeeper accepts the stapled app on macOS:

```sh
spctl -a -vv dist/*.app
```

## CI example

Store your Developer ID certificate and notarytool API key / app-specific
password in CI secrets, create the temporary keychain + profile for the job,
and run `//:notarize`:

```sh
xcrun notarytool store-credentials ci-profile \
  --key "$NOTARY_KEY_PATH" \
  --key-id "$NOTARY_KEY_ID" \
  --issuer "$NOTARY_ISSUER_ID"

bazel run -c opt //:notarize -- \
  --keychain-profile ci-profile \
  --output dist/
```

## Create, sign, and notarize a DMG

After notarizing and stapling the `.app` into `dist/`, package a `.dmg`, sign
the `.dmg`, notarize it, and staple the `.dmg` as well:

```sh
hdiutil create \
  -volname "My App" \
  -srcfolder dist/MyApp.app \
  -ov -format UDZO \
  dist/MyApp.dmg

codesign --force --sign "Developer ID Application: Example Corp (TEAMID1234)" \
  --timestamp \
  dist/MyApp.dmg

xcrun notarytool submit dist/MyApp.dmg \
  --keychain-profile my-profile \
  --wait

xcrun stapler staple dist/MyApp.dmg
xcrun stapler validate dist/MyApp.dmg
```

If you build `.dmg` files inside Bazel, you can also wrap the stapled `.app`
with [`bazel-create-dmg`](https://github.com/mgbowen/bazel-create-dmg), then
run the same `codesign`, `notarytool submit`, and `stapler staple` commands on
the resulting `.dmg`.
