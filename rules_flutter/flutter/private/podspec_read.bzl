"""Static reader and spoke wiring for CocoaPods plugin .podspec files (POD-12).

A podspec the reader cannot translate (an untranslated field, syntax left
open, two podspecs for one platform) refuses the Apple platform it describes,
not the fetch: the reader returns the refusal, and the spoke raises it where
an Apple build reaches that platform's library (`apple_refused`), so a lock
that holds the plugin still serves every other build.
"""

load(":flutter_apple_plugin_defines.bzl", "dedupe_plugin_defines")
load(
    ":podspec_read_check.bzl",
    "checked_podspec_tokens",
    "podspec_syntax_error",
)
load(
    ":podspec_read_ruby.bzl",
    "format_rhs_raw",
    "lex_podspec_checked",
    "parse_resource_bundles_map",
    "parse_string_list_tokens",
)
load(
    ":podspec_read_stmt.bzl",
    "END_OPENERS",
    "read_statement_or_block_open",
    "skip_condition_header",
)
load(
    ":podspec_read_xcconfig.bzl",
    "splice_podspec_defines",
    "xcconfig_hash_defines",
    "xcconfig_merge_defines",
)
load(":starlark_literal.bzl", "starlark_string_literal")

visibility(["//flutter/..."])

_STMT_SKIP_RECVS = (
    "if",
    "unless",
    "elsif",
    "else",
    "case",
    "when",
    "begin",
    "end",
    "return",
)

def podspec_unsupported_field_error(plugin, podspec_path, line, field, raw_value):
    """Format Message 5 for an untranslated podspec field.

    Args:
        plugin: Plugin name string.
        podspec_path: Repository-relative podspec path string.
        line: 1-based line number integer.
        field: Field name as written in podspec.
        raw_value: Raw RHS expression string.

    Returns:
        Formatted error message string.
    """
    return (
        'Flutter plugin "%s": %s:%d declares %s (%s), which rules_flutter does not build for plugins. ' % (
            plugin,
            podspec_path,
            line,
            field,
            raw_value,
        ) + "Replace the plugin's BUILD file with an overlay (flutter.plugin_overlays)."
    )

def _normalize_library_name(lib):
    """Normalize CocoaPods library name by stripping 'lib' prefix when len > 3."""
    if len(lib) > 3 and lib.startswith("lib"):
        return lib[3:]
    return lib

def _has_glob_wildcard(s):
    """Check if string contains glob wildcards (*, ?, {, [)."""
    for ch in ("*", "?", "{", "["):
        if ch in s:
            return True
    return False

def _is_valid_privacy_relpath(path_str):
    """True when `path_str` is a safe relative `.xcprivacy` path with no globs or `..`."""
    if not path_str.endswith(".xcprivacy") or _has_glob_wildcard(path_str):
        return False
    if path_str.startswith("/") or "\\" in path_str:
        return False
    segments = path_str.split("/")
    if ":" in segments[0]:
        return False
    kept = []
    for idx in range(len(segments)):
        seg = segments[idx]
        if seg == "" or seg == "..":
            return False
        if seg == "." and idx > 0:
            return False
        if seg != ".":
            kept.append(seg)
    return len(kept) > 0

def _accumulate_unique(target_list, new_items):
    """Append `new_items` to `target_list` preserving first-seen declaration order."""
    for item in new_items:
        if item not in target_list:
            target_list.append(item)

def _is_scope_active(scope, platform):
    """True when podspec platform scope (`""`, `"ios"`, `"osx"`, `"macos"`) matches `platform`."""
    if not scope:
        return True
    if scope == "ios":
        return platform == "ios"
    if scope in ("osx", "macos"):
        return platform == "macos"
    return False

_KNOWN_PODSPEC_PLATFORMS = ("ios", "osx", "macos", "tvos", "watchos", "visionos")

def _is_skipping(block_stack):
    """True when any active enclosing block on `block_stack` skips statements."""
    for entry in block_stack:
        if entry["skip"]:
            return True
    return False

def _is_pod_spec_header(header):
    """True when `header` opens a top-level `Pod::Spec.new` block."""
    return (
        len(header) >= 5 and
        header[0].kind == "word" and header[0].text == "Pod" and
        header[1].text == "::" and
        header[2].kind == "word" and header[2].text == "Spec" and
        header[3].kind == "op" and header[3].text == "." and
        header[4].kind == "word" and header[4].text == "new"
    )

def _stmt_is_skipped(blocks):
    """True when any enclosing block in `blocks` is skipped or inactive for `platform`."""
    for b in blocks:
        if b["skip"] or b.get("platform_active") == False:
            return True
    return False

def _is_subspec_header(header):
    """True when `header` opens a `subspec` block (`<recv>[.<scope>].subspec ...`)."""
    if (
        len(header) >= 3 and
        header[0].kind == "word" and
        header[1].kind == "op" and header[1].text == "." and
        header[2].kind == "word" and header[2].text == "subspec"
    ):
        return True
    return (
        len(header) >= 5 and
        header[0].kind == "word" and
        header[1].kind == "op" and header[1].text == "." and
        header[2].kind == "word" and
        header[3].kind == "op" and header[3].text == "." and
        header[4].kind == "word" and header[4].text == "subspec"
    )

def _extract_platform_name(tok):
    """Extract a CocoaPods platform name from `:sym` or `'str'` token, or `None`."""
    if tok.kind == "other" and tok.text.startswith(":"):
        name = tok.text[1:]
        return name if name in _KNOWN_PODSPEC_PLATFORMS else None
    if tok.kind == "str" and not tok.interp:
        return tok.text if tok.text in _KNOWN_PODSPEC_PLATFORMS else None
    return None

def _subspec_platform_active(assign, platform):
    """Return False for an inactive subspec `platform`/`platforms`, True for active, or None."""
    if assign.scope or assign.attr not in ("platform", "platforms") or not assign.rhs:
        return None
    rhs = assign.rhs
    if assign.attr == "platform":
        name = _extract_platform_name(rhs[0])
        if name == None:
            return None
        if len(rhs) > 1 and not (rhs[1].kind == "op" and rhs[1].text == ","):
            return None
        return _is_scope_active(name, platform)
    if len(rhs) == 1:
        name = _extract_platform_name(rhs[0])
        return _is_scope_active(name, platform) if name != None else None
    if len(rhs) >= 3 and rhs[0].kind == "op" and rhs[0].text == "[" and rhs[-1].kind == "op" and rhs[-1].text == "]":
        names = []
        expect_item = True
        for tok in rhs[1:-1]:
            if expect_item:
                name = _extract_platform_name(tok)
                if name == None:
                    return None
                names.append(name)
                expect_item = False
            elif tok.kind == "op" and tok.text == ",":
                expect_item = True
            else:
                return None
        if not names:
            return None
        for name in names:
            if _is_scope_active(name, platform):
                return True
        return False
    if len(rhs) >= 5 and rhs[0].kind == "op" and rhs[0].text == "{" and rhs[-1].kind == "op" and rhs[-1].text == "}":
        names = []
        i = 1
        end = len(rhs) - 1
        for _ in range(end):
            if i >= end:
                break
            name = _extract_platform_name(rhs[i])
            if name == None or i + 2 >= end or rhs[i + 1].kind != "op" or rhs[i + 1].text != "=>":
                return None
            names.append(name)
            i += 2
            for _ in range(end - i + 1):
                if i >= end:
                    break
                if rhs[i].kind == "op" and rhs[i].text == ",":
                    i += 1
                    break
                i += 1
        if not names:
            return None
        for name in names:
            if _is_scope_active(name, platform):
                return True
        return False
    return None

def _should_skip_opened_block(header, platform):
    """True when `header` opens a `test_spec`, `app_spec`, or inactive platform `subspec`."""
    for idx in range(len(header) - 1):
        if header[idx].kind == "op" and header[idx].text == "." and header[idx + 1].kind == "word":
            if header[idx + 1].text in ("test_spec", "app_spec"):
                return True
    if (
        len(header) >= 5 and
        header[0].kind == "word" and
        header[1].kind == "op" and header[1].text == "." and
        header[2].kind == "word" and
        header[3].kind == "op" and header[3].text == "." and
        header[4].kind == "word" and header[4].text == "subspec"
    ):
        return not _is_scope_active(header[2].text, platform)
    return False

def _parse_attr_assignment(stmt_tokens):
    """Parse `<recv>[.<scope>].<attr> (=|+=) <rhs>` from `stmt_tokens`, or `None`."""
    m = len(stmt_tokens)
    if m < 4 or stmt_tokens[0].kind != "word" or stmt_tokens[0].text in _STMT_SKIP_RECVS:
        return None
    if stmt_tokens[1].kind != "op" or stmt_tokens[1].text != "." or stmt_tokens[2].kind != "word":
        return None
    if stmt_tokens[3].kind == "op" and stmt_tokens[3].text in ("=", "+="):
        return struct(
            scope = "",
            attr = stmt_tokens[2].text,
            line = stmt_tokens[0].line,
            rhs = stmt_tokens[4:],
        )
    if (
        m >= 6 and
        stmt_tokens[3].kind == "op" and stmt_tokens[3].text == "." and
        stmt_tokens[4].kind == "word" and
        stmt_tokens[5].kind == "op" and stmt_tokens[5].text in ("=", "+=")
    ):
        return struct(
            scope = stmt_tokens[2].text,
            attr = stmt_tokens[4].text,
            line = stmt_tokens[0].line,
            rhs = stmt_tokens[6:],
        )
    return None

def _handle_link_field(rhs_tokens, raw_rhs, meta, target_list, is_library):
    """Parse and accumulate `frameworks`, `weak_frameworks`, or `libraries`; the refusal, or None."""
    parsed = parse_string_list_tokens(rhs_tokens)
    if parsed == None:
        return podspec_unsupported_field_error(meta.plugin, meta.path, meta.line, meta.attr, raw_rhs)
    if is_library:
        parsed = [_normalize_library_name(x) for x in parsed]
    _accumulate_unique(target_list, parsed)
    return None

def _handle_resources(rhs_tokens, raw_rhs, meta, privacy_manifests):
    """Parse `resources` / `resource`, keeping `.xcprivacy`-only lists; the refusal of others, or None."""
    parsed = parse_string_list_tokens(rhs_tokens)
    if parsed != None:
        all_privacy = True
        for item in parsed:
            if not _is_valid_privacy_relpath(item):
                all_privacy = False
                break
        if all_privacy:
            _accumulate_unique(privacy_manifests, parsed)
            return None
    return podspec_unsupported_field_error(meta.plugin, meta.path, meta.line, meta.attr, raw_rhs)

def _handle_resource_bundles(rhs_tokens, raw_rhs, meta, privacy_manifests, resource_bundle_manifests):
    """Parse `resource_bundles`, keeping `.xcprivacy`-only hashes; the refusal of others, or None."""
    parsed = parse_resource_bundles_map(rhs_tokens)
    if parsed != None:
        all_privacy = True
        values = []
        pairs = []
        for bundle_key, entry_vals in parsed:
            for item in entry_vals:
                if not _is_valid_privacy_relpath(item):
                    all_privacy = False
                    break
                values.append(item)
                pairs.append((bundle_key, item))
            if not all_privacy:
                break
        if all_privacy:
            _accumulate_unique(privacy_manifests, values)
            resource_bundle_manifests.extend(pairs)
            return None
    return podspec_unsupported_field_error(meta.plugin, meta.path, meta.line, meta.attr, raw_rhs)

def _parse_dependency_call(stmt_tokens):
    """Parse `<recv>[.<scope>].dependency[(] <str> [, ...] [)]` from `stmt_tokens`, or `None`."""
    m = len(stmt_tokens)
    if m < 4 or stmt_tokens[0].kind != "word" or stmt_tokens[0].text in _STMT_SKIP_RECVS:
        return None
    if stmt_tokens[1].kind != "op" or stmt_tokens[1].text != "." or stmt_tokens[2].kind != "word":
        return None
    if stmt_tokens[2].text == "dependency":
        scope = ""
        args = stmt_tokens[3:]
    elif (
        m >= 6 and
        stmt_tokens[3].kind == "op" and stmt_tokens[3].text == "." and
        stmt_tokens[4].kind == "word" and stmt_tokens[4].text == "dependency"
    ):
        scope = stmt_tokens[2].text
        args = stmt_tokens[5:]
    else:
        return None
    if not args:
        return None
    if args[0].kind == "op" and args[0].text == "(":
        depth = 0
        close_idx = -1
        for i in range(len(args)):
            t = args[i]
            if t.kind == "op" and t.text == "(":
                depth += 1
            elif t.kind == "op" and t.text == ")":
                depth -= 1
                if depth == 0:
                    close_idx = i
                    break
        if close_idx < 2:
            return None
        trailing = args[close_idx + 1:]
        if trailing:
            if trailing[0].kind == "op" and trailing[0].text == ",":
                if close_idx != 2 or len(trailing) < 2:
                    return None
            elif not (trailing[0].kind == "word" and trailing[0].text in ("if", "unless")):
                return None
        args = args[1:close_idx]
    if not args:
        return None
    first = args[0]
    if first.kind != "str" or first.interp or not first.text:
        return None
    if len(args) > 1 and not (
        (args[1].kind == "op" and args[1].text == ",") or
        (args[1].kind == "word" and args[1].text in ("if", "unless"))
    ):
        return None
    return struct(scope = scope, name = first.text)

def _podspec_stem(podspec_path):
    """Basename of `podspec_path` without `.podspec`, for self-subspec filtering."""
    base = podspec_path.rpartition("/")[2] if "/" in podspec_path else podspec_path
    return base[:-len(".podspec")] if base.endswith(".podspec") else base

def _filtered_pod_dependencies(raw_deps, pod_name):
    """Drop Flutter engine pods and self-subspecs from `raw_deps`, preserving order."""
    out = []
    for dep in raw_deps:
        if dep in ("Flutter", "FlutterMacOS"):
            continue
        if pod_name and (dep == pod_name or dep.startswith(pod_name + "/")):
            continue
        if dep not in out:
            out.append(dep)
    return out

def _dispatch_statement_attr(assign, content, plugin, podspec_path, collected, top_level = True, skip_vendored = False):
    """Dispatch a recognized podspec attribute assignment to its POD-12 handler; the refusal, or None."""
    attr = assign.attr
    raw_rhs = format_rhs_raw(content, assign.rhs)
    meta = struct(plugin = plugin, path = podspec_path, line = assign.line, attr = attr)
    if attr == "name" and not assign.scope and top_level:
        parsed_name = parse_string_list_tokens(assign.rhs)
        if parsed_name and len(parsed_name) == 1:
            collected.pod_name["value"] = parsed_name[0]
    elif attr == "module_name" and not assign.scope and top_level:
        parsed_module_name = parse_string_list_tokens(assign.rhs)
        if parsed_module_name and len(parsed_module_name) == 1:
            collected.module_name["value"] = parsed_module_name[0]
    elif attr in ("vendored_frameworks", "vendored_framework", "vendored_libraries", "vendored_library"):
        if skip_vendored:
            return None
        return podspec_unsupported_field_error(plugin, podspec_path, assign.line, attr, raw_rhs)
    elif attr in ("frameworks", "framework"):
        return _handle_link_field(assign.rhs, raw_rhs, meta, collected.frameworks, False)
    elif attr in ("weak_frameworks", "weak_framework"):
        return _handle_link_field(assign.rhs, raw_rhs, meta, collected.weak_frameworks, False)
    elif attr in ("libraries", "library"):
        return _handle_link_field(assign.rhs, raw_rhs, meta, collected.libraries, True)
    elif attr in ("resources", "resource"):
        return _handle_resources(assign.rhs, raw_rhs, meta, collected.privacy_manifests)
    elif attr == "resource_bundles":
        return _handle_resource_bundles(
            assign.rhs,
            raw_rhs,
            meta,
            collected.privacy_manifests,
            collected.resource_bundle_manifests,
        )
    elif attr in ("pod_target_xcconfig", "xcconfig"):
        collected.defines.extend(xcconfig_hash_defines(assign.rhs))
    return None

def _step_keyword_at_stmt_start(tokens, n, idx, block_stack):
    """Handle statement-leading block keywords (`end`, `}`, `else`, `elsif`, `if`, ...)."""
    tok = tokens[idx]
    if tok.kind == "nl" or (tok.kind == "op" and tok.text == ";"):
        return idx + 1
    if tok.kind == "op" and tok.text == "}":
        if block_stack and block_stack[-1]["closer"] == "}":
            block_stack.pop()
        return idx + 1
    if tok.kind != "word":
        return -1
    kw = tok.text
    if kw == "end":
        if block_stack and block_stack[-1]["closer"] == "end":
            block_stack.pop()
        return idx + 1
    if kw in ("else", "ensure"):
        return idx + 1
    if kw in ("elsif", "when", "rescue"):
        return skip_condition_header(tokens, n, idx, False)
    if kw == "begin":
        block_stack.append({"closer": "end", "skip": _is_skipping(block_stack), "line": tok.line})
        return idx + 1
    if kw in END_OPENERS:
        block_stack.append({"closer": "end", "skip": _is_skipping(block_stack), "line": tok.line})
        return skip_condition_header(tokens, n, idx, kw in ("while", "until", "for"))
    return -1

def read_plugin_podspec(text, podspec_path, plugin, platform, skip_vendored = False):
    """Statically parse a plugin `.podspec` for SDK link settings and privacy manifests.

    Args:
        text: Full `.podspec` text string.
        podspec_path: Repository-relative path string of the `.podspec`.
        plugin: Pub plugin name string.
        platform: Target Apple platform (`"ios"` or `"macos"`).
        skip_vendored: Whether to ignore `vendored_frameworks` / `vendored_libraries` lines.

    Returns:
        `struct(frameworks, weak_frameworks, libraries, privacy_manifests,
        defines, dependencies, sdk_frameworks, weak_sdk_frameworks,
        sdk_dylibs, error)`;
        `defines` holds the static `GCC_PREPROCESSOR_DEFINITIONS` entries,
        last wins. `dependencies` holds external pod dependency names (not
        `Flutter` / `FlutterMacOS` or self-subspecs). `error` is None, or the
        refusal of a podspec the reader cannot translate, and then every list
        is empty.
    """
    frameworks = []
    weak_frameworks = []
    libraries = []
    privacy_manifests = []
    resource_bundle_manifests = []
    defines = []
    raw_dependencies = []
    pod_name = {"value": _podspec_stem(podspec_path)}
    module_name = {"value": ""}
    collected = struct(
        frameworks = frameworks,
        weak_frameworks = weak_frameworks,
        libraries = libraries,
        privacy_manifests = privacy_manifests,
        resource_bundle_manifests = resource_bundle_manifests,
        defines = defines,
        pod_name = pod_name,
        module_name = module_name,
    )
    checked = checked_podspec_tokens(lex_podspec_checked(text), plugin, podspec_path)
    if checked.error:
        return _refused_podspec(checked.error)
    tokens = checked.tokens
    n = len(tokens)
    statements = []
    block_stack = []
    idx = 0
    for _ in range(n + 1):
        if idx >= n:
            break
        kw_next = _step_keyword_at_stmt_start(tokens, n, idx, block_stack)
        if kw_next >= 0:
            idx = kw_next
            continue
        start_line = tokens[idx].line
        item = read_statement_or_block_open(tokens, n, idx)
        idx = item.next_idx
        if item.is_block:
            skip = _is_skipping(block_stack) or _should_skip_opened_block(item.header, platform)
            block_stack.append({
                "closer": item.closer,
                "skip": skip,
                "line": start_line,
                "can_gate": _is_pod_spec_header(item.header) or _is_subspec_header(item.header),
                "platform_active": None,
            })
            continue
        if item.open_line:
            return _refused_podspec(podspec_syntax_error(plugin, podspec_path, item.open_line, "an unclosed block"))
        if _is_skipping(block_stack) or not item.tokens:
            continue
        assign = _parse_attr_assignment(item.tokens)
        if assign != None and block_stack and block_stack[-1].get("can_gate"):
            active = _subspec_platform_active(assign, platform)
            if active != None:
                block_stack[-1]["platform_active"] = active
        statements.append(struct(
            tokens = item.tokens,
            assign = assign,
            blocks = list(block_stack),
            top_level = len(block_stack) <= 1,
        ))
    if block_stack:
        open_line = block_stack[0]["line"]
        return _refused_podspec(podspec_syntax_error(plugin, podspec_path, open_line, "an unclosed block (missing `end` or `}`)"))

    for stmt in statements:
        if _stmt_is_skipped(stmt.blocks):
            continue
        assign = stmt.assign
        if assign == None:
            dep_call = _parse_dependency_call(stmt.tokens)
            if dep_call != None:
                if _is_scope_active(dep_call.scope, platform):
                    raw_dependencies.append(dep_call.name)
            else:
                collected.defines.extend(xcconfig_merge_defines(stmt.tokens, platform))
        elif _is_scope_active(assign.scope, platform):
            error = _dispatch_statement_attr(
                assign,
                text,
                plugin,
                podspec_path,
                collected,
                top_level = stmt.top_level,
                skip_vendored = skip_vendored,
            )
            if error:
                return _refused_podspec(error)

    resolved_pod_name = pod_name["value"]
    resolved_module_name = module_name["value"] or resolved_pod_name
    privacy_bundle_manifests = []
    for raw_bundle, rel_manifest in resource_bundle_manifests:
        resolved_bundle = _resolve_resource_bundle_name(
            raw_bundle,
            resolved_pod_name,
            resolved_module_name,
        )
        if resolved_bundle:
            privacy_bundle_manifests.append((resolved_bundle, rel_manifest))

    return struct(
        frameworks = frameworks,
        weak_frameworks = weak_frameworks,
        libraries = libraries,
        privacy_manifests = privacy_manifests,
        privacy_bundle_manifests = privacy_bundle_manifests,
        defines = dedupe_plugin_defines(defines),
        dependencies = _filtered_pod_dependencies(raw_dependencies, pod_name["value"]),
        sdk_frameworks = frameworks,
        weak_sdk_frameworks = weak_frameworks,
        sdk_dylibs = libraries,
        error = None,
    )

def _resolve_resource_bundle_name(raw_key, pod_name, module_name):
    """Resolve CocoaPods bundle key interpolations (`#{s.module_name}`, `#{s.name}`) to a bundle base name."""
    name = (
        raw_key
            .replace("#{s.module_name}", module_name)
            .replace("#{spec.module_name}", module_name)
            .replace("#{s.name}", pod_name)
            .replace("#{spec.name}", pod_name)
            .strip()
    )
    if name.endswith(".bundle"):
        name = name[:-len(".bundle")]
    if not name or "#{" in name or "/" in name or "\\" in name or ".." in name:
        return None
    return name

def _refused_podspec(error):
    """What `read_plugin_podspec` returns for a podspec it refuses: nothing read, and the refusal."""
    return struct(
        frameworks = [],
        weak_frameworks = [],
        libraries = [],
        privacy_manifests = [],
        privacy_bundle_manifests = [],
        defines = [],
        dependencies = [],
        sdk_frameworks = [],
        weak_sdk_frameworks = [],
        sdk_dylibs = [],
        error = error,
    )

def resolve_podspec_privacy_path(podspec_dir, rel_path, plugin, podspec_path):
    """Resolve a podspec `.xcprivacy` path relative to `podspec_dir`, rejecting traversal.

    Args:
        podspec_dir: Directory containing the `.podspec` (e.g. `"ios"` or `"darwin"`).
        rel_path: Relative path declared in the `.podspec`.
        plugin: Pub plugin name string.
        podspec_path: Repository-relative `.podspec` path string.

    Returns:
        Normalized repository-relative path string.
    """
    if not _is_valid_privacy_relpath(rel_path):
        fail(
            'Flutter plugin "%s": %s declares invalid privacy manifest path %r ' % (
                plugin,
                podspec_path,
                rel_path,
            ) + '(must be a relative path without ".." segments)',
        )
    segs = [s for s in rel_path.split("/") if s and s != "."]
    prefix = [s for s in podspec_dir.split("/") if s and s != "."]
    return "/".join(prefix + segs)

def _splice_apple_target(content, marker, insert_text, defines):
    """Splice link-setting lines and defines into the target block that follows `marker`.

    Args:
        content: Spoke BUILD content string.
        marker: The `    name = "...",` line that opens the target.
        insert_text: Link-setting attribute lines to insert before `visibility`.
        defines: Podspec defines to splice as `plugin_defines`; empty for none.

    Returns:
        Patched BUILD content string, unchanged when the target is absent.
    """
    head, sep, tail = content.partition(marker)
    if not sep:
        return content
    block, vis_sep, vis_tail = tail.partition("\n    visibility = ")
    if not vis_sep:
        return content
    block = splice_podspec_defines(block, defines)
    return head + sep + block + "\n" + insert_text + "    visibility = " + vis_tail

def splice_apple_podspec_link_settings(content, plugin, apple):
    """Splice non-empty SDK link attributes into a rendered spoke BUILD file.

    Args:
        content: Spoke BUILD content string.
        plugin: Pub plugin name string.
        apple: Struct carrying `ios_podspec` and `macos_podspec`.

    Returns:
        Patched BUILD content string.
    """
    for platform in ("ios", "macos"):
        attr_name = platform + "_podspec"
        podspec = getattr(apple, attr_name) if hasattr(apple, attr_name) else None
        if not podspec:
            continue
        lines = []
        if podspec.frameworks:
            lines.append("    sdk_frameworks = %s," % starlark_string_literal(podspec.frameworks))
        if podspec.weak_frameworks:
            lines.append("    weak_sdk_frameworks = %s," % starlark_string_literal(podspec.weak_frameworks))
        if podspec.libraries:
            lines.append("    sdk_dylibs = %s," % starlark_string_literal(podspec.libraries))
        defines = getattr(podspec, "defines", [])
        if not lines and not defines:
            continue
        insert_text = "\n".join(lines) + "\n" if lines else ""
        content = _splice_apple_target(
            content,
            '    name = "%s_apple_%s",\n' % (plugin, platform),
            insert_text,
            defines,
        )
    return content

def _has_darwin_srcs(srcs):
    """True when `srcs` includes a shared `darwin/` source directory."""
    for src in srcs:
        if src == "darwin" or src.startswith("darwin/"):
            return True
    return False

def with_apple_podspecs(ctx, plugin, apple):
    """`apple` with its platforms' podspecs read, when it does not carry them yet.

    Args:
        ctx: The spoke's repository context.
        plugin: Pub plugin name string.
        apple: Struct from `detect_apple_plugin_sources` (or minimal `macos_srcs`/`ios_srcs` test struct).

    Returns:
        `apple` when it carries `ios_podspec` or `macos_podspec`; otherwise
        `struct(macos_srcs, ios_srcs, macos_podspec, ios_podspec,
        macos_podspec_error, ios_podspec_error)` from `detect_apple_podspecs`.
    """
    if hasattr(apple, "ios_podspec") or hasattr(apple, "macos_podspec"):
        return apple
    macos_srcs = apple.macos_srcs if hasattr(apple, "macos_srcs") else []
    ios_srcs = apple.ios_srcs if hasattr(apple, "ios_srcs") else []
    skip_ios_vendored = getattr(getattr(ctx, "attr", None), "has_swiftpm_model", False) and (
        ctx.path("ios/" + plugin + "/Package.swift").exists or
        ctx.path("darwin/" + plugin + "/Package.swift").exists
    )
    detected = detect_apple_podspecs(
        ctx,
        plugin,
        macos_srcs,
        ios_srcs,
        _has_darwin_srcs(macos_srcs),
        _has_darwin_srcs(ios_srcs),
        skip_ios_vendored = skip_ios_vendored,
    )
    return struct(
        macos_srcs = macos_srcs,
        ios_srcs = ios_srcs,
        macos_podspec = detected.macos_podspec,
        ios_podspec = detected.ios_podspec,
        macos_podspec_error = detected.macos_error,
        ios_podspec_error = detected.ios_error,
    )

def _scan_directory_podspecs(ctx, plugin, dir_path):
    """Scan `dir_path` for `*.podspec` files: `(path or None, None)`, or `(None, refusal)` naming the sorted filenames of several."""
    dir_node = ctx.path(dir_path)
    podspecs = []
    if dir_node.exists and hasattr(dir_node, "readdir"):
        podspecs = sorted([
            c.basename
            for c in dir_node.readdir()
            if not (hasattr(c, "is_dir") and c.is_dir) and c.basename.endswith(".podspec")
        ])
    if not podspecs:
        single = dir_path + "/" + plugin + ".podspec"
        if ctx.path(single).exists:
            podspecs = [plugin + ".podspec"]
    if len(podspecs) > 1:
        return None, 'Flutter plugin "%s": multiple podspecs found in %s: %s' % (
            plugin,
            dir_path,
            ", ".join(podspecs),
        )
    if len(podspecs) == 1:
        return dir_path + "/" + podspecs[0], None
    return None, None

def _discover_platform_podspec_paths(ctx, plugin, platform, shared_darwin):
    """Find active `.podspec` path(s) for `platform` (`<platform>/`, plus `darwin/` when applicable): `(paths, refusal or None)`."""
    plat_spec, error = _scan_directory_podspecs(ctx, plugin, platform)
    if error:
        return [], error
    paths = [plat_spec] if plat_spec else []
    if shared_darwin or not plat_spec:
        darwin_spec, error = _scan_directory_podspecs(ctx, plugin, "darwin")
        if error:
            return [], error
        if darwin_spec:
            paths.append(darwin_spec)
    return paths, None

def detect_apple_privacy_manifests(ctx, source_dirs):
    """Find each plugin source dir's `PrivacyInfo.xcprivacy` file.

    Apple requires every framework to ship a privacy manifest since
    iOS 17.4 / macOS 14.4; App Store submission walks the bundle for
    `*.xcprivacy` files and aggregates them into the app's privacy
    report. CocoaPods/SwiftPM bundle them automatically as framework
    resources; we mirror by collecting them here and threading them
    through to `flutter_plugin`'s `apple_privacy_files` select.

    Two source-tree layouts occur in plugins before podspec lookup:

    * **Pattern A** (e.g. `package_info_plus`, `share_plus`):
      `<source_dir>/PrivacyInfo.xcprivacy`.
    * **Pattern B** (e.g. `path_provider_foundation`, `record_ios`,
      `webview_flutter_wkwebview`):
      `<source_dir>/Resources/PrivacyInfo.xcprivacy`.

    Args:
        ctx: The repository context of the repository rule implementation that calls this helper.
        source_dirs: List of source directory relative paths.

    Returns:
        Sorted, deduplicated list of relative paths.
    """
    manifests = {}
    for src_dir in source_dirs:
        for relpath in (
            src_dir + "/PrivacyInfo.xcprivacy",
            src_dir + "/Resources/PrivacyInfo.xcprivacy",
        ):
            if ctx.path(relpath).exists:
                manifests[relpath] = True
    return sorted(manifests.keys())

def _read_platform_podspecs(ctx, plugin, platform, srcs, shared_darwin, skip_vendored = False):
    """Read and merge podspec(s) and existing privacy manifests for one Apple platform.

    Returns `(podspec or None, manifests, refusal or None)`; a refused
    platform has no podspec, and only the manifests of its source directories.
    """
    manifests = {m: True for m in detect_apple_privacy_manifests(ctx, srcs)}
    if not srcs:
        return None, sorted(manifests.keys()), None
    spec_paths, error = _discover_platform_podspec_paths(ctx, plugin, platform, shared_darwin)
    if error:
        return None, sorted(manifests.keys()), error
    if not spec_paths:
        return None, sorted(manifests.keys()), None
    dir_manifests = sorted(manifests.keys())
    frameworks = []
    weak_frameworks = []
    libraries = []
    raw_manifests = []
    privacy_bundles = {}
    defines = []
    dependencies = []
    for spec_path in spec_paths:
        spec_dir = spec_path[:spec_path.rfind("/")]
        parsed = read_plugin_podspec(ctx.read(spec_path), spec_path, plugin, platform, skip_vendored = skip_vendored)
        if parsed.error:
            return None, dir_manifests, parsed.error
        _accumulate_unique(frameworks, parsed.frameworks)
        _accumulate_unique(weak_frameworks, parsed.weak_frameworks)
        _accumulate_unique(libraries, parsed.libraries)
        _accumulate_unique(raw_manifests, parsed.privacy_manifests)
        _accumulate_unique(dependencies, parsed.dependencies)
        defines.extend(parsed.defines)
        for rel_m in parsed.privacy_manifests:
            full_p = resolve_podspec_privacy_path(spec_dir, rel_m, plugin, spec_path)
            if ctx.path(full_p).exists:
                manifests[full_p] = True
        for bundle_name, rel_m in parsed.privacy_bundle_manifests:
            full_p = resolve_podspec_privacy_path(spec_dir, rel_m, plugin, spec_path)
            if full_p not in privacy_bundles and ctx.path(full_p).exists:
                privacy_bundles[full_p] = bundle_name
    merged_podspec = struct(
        frameworks = frameworks,
        weak_frameworks = weak_frameworks,
        libraries = libraries,
        privacy_manifests = raw_manifests,
        privacy_bundles = privacy_bundles,
        defines = dedupe_plugin_defines(defines),
        dependencies = dependencies,
        sdk_frameworks = frameworks,
        weak_sdk_frameworks = weak_frameworks,
        sdk_dylibs = libraries,
        error = None,
    )
    return merged_podspec, sorted(manifests.keys()), None

def detect_apple_podspecs(
        ctx,
        plugin,
        macos_srcs,
        ios_srcs,
        macos_shared_darwin,
        ios_shared_darwin,
        skip_ios_vendored = False):
    """Detect and parse platform podspecs, merging existing `.xcprivacy` manifests.

    Args:
        ctx: The repository context of the repository rule implementation that calls this helper.
        plugin: Pub plugin name string.
        macos_srcs: List of macOS source dirs.
        ios_srcs: List of iOS source dirs.
        macos_shared_darwin: Bool for macOS `sharedDarwinSource`.
        ios_shared_darwin: Bool for iOS `sharedDarwinSource`.
        skip_ios_vendored: Whether to ignore `vendored_frameworks` / `vendored_libraries` on iOS
            (true when the app uses `swiftpm_model` and the plugin has an iOS/Darwin `Package.swift`).

    Returns:
        `struct(macos_podspec, ios_podspec, macos_manifests, ios_manifests,
        macos_error, ios_error)`: a platform whose podspec is refused has no
        podspec and its refusal in `<platform>_error`, otherwise None.
    """
    macos_podspec, macos_manifests, macos_error = _read_platform_podspecs(
        ctx,
        plugin,
        "macos",
        macos_srcs,
        macos_shared_darwin,
    )
    ios_podspec, ios_manifests, ios_error = _read_platform_podspecs(
        ctx,
        plugin,
        "ios",
        ios_srcs,
        ios_shared_darwin,
        skip_vendored = skip_ios_vendored,
    )
    return struct(
        macos_podspec = macos_podspec,
        ios_podspec = ios_podspec,
        macos_manifests = macos_manifests,
        ios_manifests = ios_manifests,
        macos_error = macos_error,
        ios_error = ios_error,
    )
