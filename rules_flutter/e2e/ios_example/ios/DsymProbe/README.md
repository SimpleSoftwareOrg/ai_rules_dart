# DsymProbe fixture files

Two files sit beside each other here for the macOS `dsym` and `xcarchive`
tests in `../../BUILD.bazel`:

- `Info.plist` is the probe framework's own empty plist. rules_apple merges an
  embedded framework's plist into the app's root `Info.plist`; the runner
  template's `APP_NAME` values would collide with `ios/Runner/Info.plist`'s.
  The comment on `dsym_probe_framework` in `BUILD.bazel` says the same.
- `dsym_placeholder.mobileprovision` is the synthetic placeholder profile
  passed as `provisioning_profile` to the `dsym` and archive device app
  targets.

## About `dsym_placeholder.mobileprovision`

It is not an Apple provisioning profile. It is a CMS SignedData envelope
(`openssl cms -sign -nodetach -outform DER`) around a minimal XML plist,
signed with a throwaway self-signed certificate:

- subject and issuer: `CN=rules_flutter placeholder`
- RSA 2048, SHA-256; CA:TRUE, key usage digitalSignature, EKU codeSigning
- validity: Dec 21 04:25:08 2026 GMT to Nov 27 04:25:08 2126 GMT
- the matching private key was deleted after signing

There is no private key or other secret in the file, and it cannot sign for or
install on any device. It exists because rules_apple requires a
`provisioning_profile` for every device build and parses it with
`security cms -D` / openssl in `ExtractFromProvisioningProfile`. The release
archive test signs ad hoc with identity `-`, so only the parsing has to
succeed.

## Plist inside the profile

- `AppIDName`: `rules_flutter placeholder`
- `ApplicationIdentifierPrefix`: `["RDF0000000"]`
- `CreationDate`: `2026-01-01T00:00:00Z`
- `DeveloperCertificates`: one `<data>` blob, the DER of the same
  `CN=rules_flutter placeholder` certificate (blob omitted here)
- `Entitlements`:
  - `application-identifier`: `RDF0000000.*`
  - `com.apple.developer.team-identifier`: `RDF0000000`
  - `get-task-allow`: `true`
- `ExpirationDate`: `2049-01-01T00:00:00Z`
- `Name`: `rules_flutter placeholder`
- `Platform`: `["iOS"]`
- `TeamIdentifier`: `["RDF0000000"]`
- `TeamName`: `rules_flutter placeholder`
- `TimeToLive`: `3650`
- `UUID`: `00000000-0000-4000-8000-000000000000`
- `Version`: `1`

The identifiers are obvious placeholders, not a real Apple team or device.

## Re-creating an equivalent file

Run from this directory; the key and intermediates are removed afterwards:

```sh
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout placeholder.key -out placeholder.crt -days 36500 \
  -subj "/CN=rules_flutter placeholder" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=codeSigning"

CERT_B64="$(openssl x509 -in placeholder.crt -outform DER | openssl base64 -A)"

cat > profile.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AppIDName</key>
	<string>rules_flutter placeholder</string>
	<key>ApplicationIdentifierPrefix</key>
	<array>
		<string>RDF0000000</string>
	</array>
	<key>CreationDate</key>
	<date>2026-01-01T00:00:00Z</date>
	<key>DeveloperCertificates</key>
	<array>
		<data>
$CERT_B64
		</data>
	</array>
	<key>Entitlements</key>
	<dict>
		<key>application-identifier</key>
		<string>RDF0000000.*</string>
		<key>com.apple.developer.team-identifier</key>
		<string>RDF0000000</string>
		<key>get-task-allow</key>
		<true/>
	</dict>
	<key>ExpirationDate</key>
	<date>2049-01-01T00:00:00Z</date>
	<key>Name</key>
	<string>rules_flutter placeholder</string>
	<key>Platform</key>
	<array>
		<string>iOS</string>
	</array>
	<key>TeamIdentifier</key>
	<array>
		<string>RDF0000000</string>
	</array>
	<key>TeamName</key>
	<string>rules_flutter placeholder</string>
	<key>TimeToLive</key>
	<integer>3650</integer>
	<key>UUID</key>
	<string>00000000-0000-4000-8000-000000000000</string>
	<key>Version</key>
	<integer>1</integer>
</dict>
</plist>
PLIST

openssl cms -sign -nodetach -outform DER \
  -in profile.plist -signer placeholder.crt -inkey placeholder.key \
  -out dsym_placeholder.mobileprovision

rm -f placeholder.key placeholder.crt profile.plist
```

Check it with:

```sh
openssl cms -verify -noverify -inform DER -in dsym_placeholder.mobileprovision
openssl pkcs7 -inform DER -in dsym_placeholder.mobileprovision -print_certs
```
