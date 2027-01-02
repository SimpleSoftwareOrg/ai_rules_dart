"""The published packages that the reload compiler is tried on, by hand.

Only the target `real_<line>` needs them, so no other build fetches them. The
seeds of a run are for these versions.
"""

load("//dart/pub/private:pub_lock_package.bzl", "archive_fetch_error", "fetch_hosted_pub_archive")

visibility(["//dart/private/reload_compiler/..."])

# The version and pub.dev's checksum of the archive.
_PACKAGES = {
    "async": ("2.13.1", "e2eb0491ba5ddb6177742d2da23904574082139b07c1e33b8503b9f46f3e1a37"),
    "boolean_selector": ("2.1.2", "8aab1771e1243a5063b8b0ff68042d67334e3feab9e95b9490f9a6ebf73b42ea"),
    "built_collection": ("5.1.1", "376e3dd27b51ea877c28d525560790aee2e6fbb5f20e2f85d5081027d94e2100"),
    "built_value": ("8.13.0", "f87ea98192116f7093cb214551ce1929caae0681fdba282b3d8b4462adee7bb7"),
    "characters": ("1.4.1", "faf38497bda5ead2a8c7615f4f7939df04333478bf32e4173fcb06d428b5716b"),
    "clock": ("1.1.2", "fddb70d9b5277016c77a80201021d40a2247104d9f4aa7bab7157b7e3f05b84b"),
    "code_assets": ("2.2.0", "1ef22a0be3af9370bd9481ac76db114db92bfe75d5ca2b2d7bc911764478a4d9"),
    "code_builder": ("4.13.0", "811709c1badd02fc054039a13f66e0db1961865f9a314175f68c3eaeebec786f"),
    "collection": ("1.19.1", "2f5709ae4d3d59dd8f7cd309b4e023046b57d8a6c82130785d2b0e5868084e76"),
    "convert": ("3.1.2", "b30acd5944035672bc15c6b7a8b47d773e41e2f17de064350988c5d02adb1c68"),
    "crypto": ("3.0.7", "c8ea0233063ba03258fbcf2ca4d6dadfefe14f02fab57702265467a19f27fadf"),
    "drift": ("2.35.4", "3eafa443c385724806a8648129583b4b140b7472f3feb6d1f321bdcf0fc853d4"),
    "ffi": ("2.2.0", "6d7fd89431262d8f3125e81b50d3847a091d846eafcd4fdb88dd06f36d705a45"),
    "fixnum": ("1.1.1", "b6dc7065e46c974bc7c5f143080a6764ec7a4be6da1285ececdc37be96de53be"),
    "go_router": ("17.3.0", "5922b2861e2235a3504896f0d6fa07d84141b480cf52eecd2f42cd25585a9e8a"),
    "hooks": ("2.2.0", "eaac480a35ec0814146c2c48d96aaa829e0e44a7662c88ae84c9edf4bc35651f"),
    "listen": ("1.0.1", "47501a08016a43fcad79252439d723f50f14f88fa7bfd8a177e0a417e5c9e1f2"),
    "logging": ("1.3.0", "c8245ada5f1717ed44271ed1c26b8ce85ca3228fd2ffdb75468ab01979309d61"),
    "matcher": ("0.12.20", "31bd099b47c10cd1aeb55146a2d46ce0277630ecef3f7dae54ad7873f36696cd"),
    "material_color_utilities": ("0.13.0", "9c337007e82b1889149c82ed242ed1cb24a66044e30979c44912381e9be4c48b"),
    "meta": ("1.18.3", "c82594181e3312f3d0695fc95aaaf7758d75b8d4ae2bbecf223b9fd5109a059d"),
    "nested": ("1.0.0", "03bac4c528c64c95c722ec99280375a6f2fc708eec17c7b3f07253b626cd2a20"),
    "path": ("1.9.1", "75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5"),
    "petitparser": ("7.0.2", "91bd59303e9f769f108f8df05e371341b15d59e995e6806aefab827b58336675"),
    "protobuf": ("6.1.0", "13b6717366aa7ec3792dd62c19c7d33a785708224365f2db23c5ca01f1c1a0f2"),
    "provider": ("6.1.5+1", "4e82183fa20e5ca25703ead7e05de9e4cceed1fbd1eadc1ac3cb6f565a09f272"),
    "pub_semver": ("2.2.1", "261236774e8b1d69cfc6b9eabbc96c40f25e7a2d6b171f3385d4f65d5734fb24"),
    "record_use": ("1.1.1", "1cb8564af8d43b464294411db9217f5ec04891c6f22ee2c32d73ae05e88a6bd2"),
    "riverpod": ("3.5.0", "24cbce92e87088cae0dd06caac3876c0b3abfd084901e7a93a3254d6daf4937d"),
    "source_span": ("1.10.2", "56a02f1f4cd1a2d96303c0144c93bd6d909eea6bee6bf5a0e0b685edbd4c47ab"),
    "sqlite3": ("3.9.2", "1ae2e821614e7b69628ecb64273e8bc5401b14ab166ee7ea0035c35bb136cbd7"),
    "stack_trace": ("1.12.1", "8b27215b45d22309b5cddda1aa2b19bdfec9df0e765f2de506401c071d38d1b1"),
    "state_notifier": ("1.0.0", "b8677376aa54f2d7c58280d5a007f9e8774f1968d1fb1c096adcb4792fba29bb"),
    "stream_channel": ("2.1.4", "969e04c80b8bcdf826f8f16579c7b14d780458bd97f56d107d3950fdbeef059d"),
    "string_scanner": ("1.4.1", "921cd31725b72fe181906c6a94d987c78e3b98c2e205b397ea399d4054872b43"),
    "term_glyph": ("1.2.2", "7f554798625ea768a7518313e58f83891c7f5024f88e46e7182a4558850a4b8e"),
    "test_api": ("0.7.12", "2a122cbe059f8b610d3a5415f42e255b6c17b1f21eee1d960f31080237fb4f11"),
    "typed_data": ("1.4.0", "f9049c039ebfeb4cf7a7104a675823cd72dba8297f264b6637062516699fa006"),
    "uuid": ("4.5.3", "1fef9e8e11e2991bb773070d4656b7bd5d850967a2456cfc83cf47925ba79489"),
    "vector_math": ("2.4.0", "1d774bbdf6b72a0b12122fc1560c9c2d2a67db5a4a4cc2bd8a5c990ab20e3188"),
    "xml": ("7.0.1", "67f0aff7be013d107995e9b75bf4e7f2c3ef2dfdb2c8e68024bba0a7fd5756a4"),
    "yaml": ("3.1.3", "b9da305ac7c39faa3f030eccd175340f968459dae4af175130b3fc47e40d76ce"),
}

def _real_packages_impl(repository_ctx):
    for name, (version, sha256) in _PACKAGES.items():
        url = "https://pub.dev/api/archives/%s-%s.tar.gz" % (name, version)
        fetch_hosted_pub_archive(
            repository_ctx,
            name = name,
            url = url,
            sha256 = sha256,
            fetch_error = archive_fetch_error(name, version, url),
            output = "packages/" + name,
        )
        for entry in repository_ctx.path("packages/" + name).readdir():
            if entry.basename not in ["lib", "pubspec.yaml"]:
                repository_ctx.delete(entry)
    repository_ctx.file("packages.txt", "\n".join(_PACKAGES.keys()) + "\n")
    repository_ctx.file("BUILD.bazel", """# Generated by dart/private/reload_compiler/test/real_packages.bzl
exports_files(["packages.txt"])

filegroup(
    name = "packages",
    srcs = glob(["packages/**"]),
    visibility = ["//visibility:public"],
)
""")
    return repository_ctx.repo_metadata(reproducible = True)

real_packages_repo = repository_rule(
    _real_packages_impl,
    doc = "Fetches the pinned packages, each to `packages/<name>`.",
)
