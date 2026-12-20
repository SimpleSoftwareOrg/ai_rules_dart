"""Shared helpers for bundling Apple plugin `PrivacyInfo.xcprivacy` files.

Apple's privacy manifest documentation requires each bundled privacy manifest
to live inside its own resource bundle (`<name>.bundle`) as
`PrivacyInfo.xcprivacy` alongside a minimal `Info.plist` (`CFBundlePackageType`
equal to `BNDL`, without `CFBundleExecutable`). The app's own
`PrivacyInfo.xcprivacy` stays at the application root (`<App>.app/PrivacyInfo.xcprivacy`
on iOS, `Contents/Resources/PrivacyInfo.xcprivacy` on macOS) and is never
overwritten.
"""

def _sanitize_bundle_base(raw, fallback):
    """Normalizes a bundle base name to safe path characters without `.bundle`."""
    name = (raw or "").strip()
    if name.endswith(".bundle"):
        name = name[:-len(".bundle")]
    chars = []
    for i in range(len(name)):
        c = name[i]
        if c.isalnum() or c in ("_", "-", "+", "."):
            chars.append(c)
        else:
            chars.append("_")
    cleaned = "".join(chars).strip(".")
    return cleaned or fallback

def _bundle_id_suffix(bundle_name):
    """Returns a CFBundleIdentifier-safe suffix derived from `bundle_name`."""
    chars = []
    for i in range(len(bundle_name)):
        c = bundle_name[i]
        if c.isalnum() or c in ("-", "."):
            chars.append(c)
        else:
            chars.append("-")
    suffix = "".join(chars).strip(".-")
    return suffix or "privacy"

def _xml_escape(value):
    return value.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def privacy_bundle_info_plist(bundle_name):
    """Renders the minimal `Info.plist` (`CFBundlePackageType = BNDL`) for a privacy bundle.

    Deliberately omits `CFBundleExecutable`: a resource bundle contains no
    binary, and App Store Connect rejects bundles that declare an executable
    they do not ship.

    Args:
        bundle_name: The bundle base name (without `.bundle`).

    Returns:
        UTF-8 XML plist content.
    """
    bundle_id = "org.cocoapods." + _bundle_id_suffix(bundle_name)
    escaped_name = _xml_escape(bundle_name)
    return "\n".join([
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
        '<plist version="1.0">',
        "<dict>",
        "\t<key>CFBundleDevelopmentRegion</key>",
        "\t<string>en</string>",
        "\t<key>CFBundleIdentifier</key>",
        "\t<string>%s</string>" % _xml_escape(bundle_id),
        "\t<key>CFBundleInfoDictionaryVersion</key>",
        "\t<string>6.0</string>",
        "\t<key>CFBundleName</key>",
        "\t<string>%s</string>" % escaped_name,
        "\t<key>CFBundlePackageType</key>",
        "\t<string>BNDL</string>",
        "\t<key>CFBundleShortVersionString</key>",
        "\t<string>1.0.0</string>",
        "\t<key>CFBundleVersion</key>",
        "\t<string>1</string>",
        "</dict>",
        "</plist>",
        "",
    ])

def _fallback_bundle_base(manifest_file, fallback_prefix):
    """Best-effort bundle base name when a provider lacks `apple_privacy_bundles`."""
    owner = getattr(manifest_file, "owner", None)
    pkg = getattr(owner, "package", "") if owner else ""
    if pkg:
        leaf = pkg.split("/")[-1]
        if leaf:
            return leaf + "_privacy"
    return fallback_prefix + "_privacy"

def plan_privacy_manifest_bundles(app_info, fallback_prefix = "flutter_plugin"):
    """Plans non-colliding `<name>.bundle` layouts for all plugin privacy manifests.

    Args:
        app_info: `FlutterApplicationInfo` provider from `flutter_application`.
        fallback_prefix: Prefix used only if a manifest has no bundle name or owning package.

    Returns:
        Deterministically sorted `list[struct(dir_name, bundle_name, file, info_plist)]`,
        where `dir_name` ends in `.bundle` and is unique across every entry.
    """
    raw_entries = []
    seen_paths = {}

    if hasattr(app_info, "apple_privacy_bundles"):
        # lint-allow: depset-flatten terminal: bounded by transitive plugins for the bundle action
        for entry in app_info.apple_privacy_bundles.to_list():
            sp = entry.file.short_path
            if sp in seen_paths:
                continue
            seen_paths[sp] = True
            default_base = _sanitize_bundle_base(entry.package or fallback_prefix, "flutter_plugin") + "_privacy"
            raw_entries.append((
                _sanitize_bundle_base(entry.bundle_name, default_base),
                entry.file,
            ))

    if hasattr(app_info, "apple_privacy_manifests"):
        # lint-allow: depset-flatten terminal: bounded by transitive plugins for the bundle action
        for f in app_info.apple_privacy_manifests.to_list():
            sp = f.short_path
            if sp in seen_paths:
                continue
            seen_paths[sp] = True
            base = _sanitize_bundle_base(
                _fallback_bundle_base(f, fallback_prefix),
                fallback_prefix + "_privacy",
            )
            raw_entries.append((base, f))

    raw_entries = sorted(raw_entries, key = lambda item: (item[0], item[1].short_path))

    used_names = {}
    base_counts = {}
    plan = []
    for base, f in raw_entries:
        resolved = base
        if base not in used_names:
            base_counts[base] = 1
        else:
            idx = base_counts.get(base, 1) + 1
            for _ in range(len(raw_entries) + 1):
                candidate = "%s_%d" % (base, idx)
                if candidate not in used_names:
                    resolved = candidate
                    base_counts[base] = idx
                    break
                idx += 1
        used_names[resolved] = True
        plan.append(struct(
            dir_name = resolved + ".bundle",
            bundle_name = resolved,
            file = f,
            info_plist = privacy_bundle_info_plist(resolved),
        ))
    return plan
