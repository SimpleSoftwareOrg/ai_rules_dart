"""Pure Starlark CMakeLists.txt reader for Flutter desktop plugins.

Parses CMake statements without I/O so both repository rules and Starlark unit
tests drive it with plain strings.

Extracts linked system libraries for Windows plugins (#455), `pkg_check_modules`
dependencies for Linux plugins (#484), and out-of-directory sources/headers/
include paths (`add_library`, `target_include_directories`) within the package
root (#567).

Outside test blocks (`if(${include_..._tests})` / `BUILD_TESTING`), constructs
the reader cannot statically resolve (unresolved `${...}` expressions,
generator expressions, paths outside the package root, `FetchContent`, NuGet,
`find_package`, `ExternalProject_Add`, imported targets, `add_subdirectory`)
are recorded as `unsupported` diagnostic strings rather than calling `fail()`
during package loading or analysis.
"""

visibility(["//flutter/..."])

_IGNORED_LINK_KEYWORDS = {
    "PRIVATE": True,
    "PUBLIC": True,
    "INTERFACE": True,
    "debug": True,
    "optimized": True,
    "general": True,
}

_SAFE_INCLUDE_MODULES = {
    "CheckCCompilerFlag": True,
    "CheckCXXCompilerFlag": True,
    "CheckIncludeFile": True,
    "CheckIncludeFiles": True,
    "CheckLibraryExists": True,
    "CheckSymbolExists": True,
    "CMakeDependentOption": True,
    "CMakeParseArguments": True,
    "GNUInstallDirs": True,
}

_UNSUPPORTED_COMMANDS = {
    "externalproject_add": "ExternalProject_Add",
    "find_package": "find_package",
    "find_library": "find_library",
    "find_program": "find_program",
    "execute_process": "execute_process",
    "add_subdirectory": "add_subdirectory",
}

_PKG_CONFIG_KEYWORDS = {
    "REQUIRED": True,
    "QUIET": True,
    "NO_CMAKE_PATH": True,
    "NO_CMAKE_ENVIRONMENT_PATH": True,
    "IMPORTED_TARGET": True,
    "GLOBAL": True,
}

_LINUX_BASELINE_PKG_CONFIG_MODULES = {
    "gtk+-3.0": True,
    "glib-2.0": True,
    "gio-2.0": True,
}

_PKG_CONFIG_VAR_SUFFIXES = (
    "_LIBRARIES",
    "_LDFLAGS",
    "_STATIC_LIBRARIES",
    "_STATIC_LDFLAGS",
    "_LINK_LIBRARIES",
)

_PKG_CONFIG_INCLUDE_SUFFIXES = (
    "_INCLUDE_DIRS",
    "_INCLUDEDIR",
    "_STATIC_INCLUDE_DIRS",
    "_STATIC_INCLUDEDIR",
)

_ADD_LIBRARY_MODE_KEYWORDS = {
    "STATIC": True,
    "SHARED": True,
    "MODULE": True,
    "OBJECT": True,
    "EXCLUDE_FROM_ALL": True,
}

_INCLUDE_SCOPE_KEYWORDS = {
    "PRIVATE": True,
    "PUBLIC": True,
    "INTERFACE": True,
}

_INCLUDE_MODIFIER_KEYWORDS = {
    "SYSTEM": True,
    "BEFORE": True,
    "AFTER": True,
}

_DESKTOP_SRC_EXTS = {
    "c": True,
    "cc": True,
    "cpp": True,
}

_DESKTOP_HDR_EXTS = {
    "h": True,
    "hh": True,
    "hpp": True,
}

def _is_ident_char(ch):
    return (
        ("A" <= ch and ch <= "Z") or
        ("a" <= ch and ch <= "z") or
        ("0" <= ch and ch <= "9") or
        ch == "_"
    )

def _skip_line_comment(text, pos, line):
    """Advances past a `#...` line comment to the newline or EOF."""
    n = len(text)
    for _ in range(n - pos + 1):
        if pos >= n or text[pos] == "\n":
            return pos, line
        pos += 1
    return pos, line

def _match_bracket_open(text, pos):
    """If `text[pos:]` starts a CMake bracket `[=*[` delimiter, return `(eq_count, body_start)`, else `None`."""
    n = len(text)
    if pos >= n or text[pos] != "[":
        return None
    idx = pos + 1
    eq_count = 0
    for _ in range(n - idx):
        if text[idx] == "=":
            eq_count += 1
            idx += 1
        else:
            break
    if idx < n and text[idx] == "[":
        return eq_count, idx + 1
    return None

def _read_bracket_body(text, body_start, eq_count, line):
    """Reads up to the matching `]=*]` closing delimiter."""
    closing = "]" + ("=" * eq_count) + "]"
    end = text.find(closing, body_start)
    if end < 0:
        return None, len(text), line
    body = text[body_start:end]
    new_line = line + body.count("\n")
    return body, end + len(closing), new_line

def _skip_ws_and_comments(text, pos, line):
    """Skips whitespace and CMake `#` / `#[[...]]` comments."""
    n = len(text)
    for _ in range(n + 1):
        if pos >= n:
            return pos, line, None
        ch = text[pos]
        if ch == "\n":
            line += 1
            pos += 1
        elif ch in (" ", "\t", "\r"):
            pos += 1
        elif ch == "#":
            bracket = _match_bracket_open(text, pos + 1)
            if bracket != None:
                eq_count, body_start = bracket
                body, next_pos, new_line = _read_bracket_body(text, body_start, eq_count, line)
                if body == None:
                    return pos, line, (line, "unterminated bracket comment")
                pos = next_pos
                line = new_line
            else:
                pos, line = _skip_line_comment(text, pos + 1, line)
        else:
            return pos, line, None
    return pos, line, None

def _read_quoted_arg(text, pos, line):
    """Reads a `"..."` CMake argument starting after the opening quote."""
    n = len(text)
    start_line = line
    chars = []
    escaped = False
    for _ in range(n - pos + 1):
        if pos >= n:
            return None, pos, line, (start_line, "unterminated string literal")
        ch = text[pos]
        pos += 1
        if ch == "\n":
            line += 1
        if escaped:
            if ch != "\n":
                chars.append(ch)
            escaped = False
            continue
        if ch == "\\":
            escaped = True
            continue
        if ch == '"':
            return "".join(chars), pos, line, None
        chars.append(ch)
    return None, pos, line, (start_line, "unterminated string literal")

def _split_unquoted_semicolons(token):
    """Splits a bare unquoted CMake token on `;` unless it holds a generator/variable expr."""
    if ";" not in token or "$<" in token:
        return [token]
    return [part for part in token.split(";") if part != ""]

def _read_command_args(text, pos, line, cmd_line):
    """Reads arguments inside `(...)` starting after `(`."""
    n = len(text)
    args = []
    paren_depth = 1
    for _ in range(n - pos + 1):
        pos, line, err = _skip_ws_and_comments(text, pos, line)
        if err:
            return None, pos, line, err
        if pos >= n:
            return None, pos, line, (cmd_line, "unterminated command '('")
        ch = text[pos]
        if ch == ")":
            paren_depth -= 1
            pos += 1
            if paren_depth == 0:
                return args, pos, line, None
            args.append(struct(value = ")", quoted = False, line = line))
            continue
        if ch == "(":
            paren_depth += 1
            pos += 1
            args.append(struct(value = "(", quoted = False, line = line))
            continue
        if ch == '"':
            arg_line = line
            val, pos, line, qerr = _read_quoted_arg(text, pos + 1, line)
            if qerr:
                return None, pos, line, qerr
            args.append(struct(value = val, quoted = True, line = arg_line))
            continue
        bracket = _match_bracket_open(text, pos)
        if bracket != None:
            arg_line = line
            eq_count, body_start = bracket
            body, next_pos, new_line = _read_bracket_body(text, body_start, eq_count, line)
            if body == None:
                return None, pos, line, (arg_line, "unterminated bracket argument")
            args.append(struct(value = body, quoted = True, line = arg_line))
            pos = next_pos
            line = new_line
            continue

        # Unquoted argument.
        arg_line = line
        buf = []
        escaped = False
        for _ in range(n - pos + 1):
            if pos >= n:
                break
            c = text[pos]
            if escaped:
                if c != "\n":
                    buf.append(c)
                if c == "\n":
                    line += 1
                escaped = False
                pos += 1
                continue
            if c == "\\":
                escaped = True
                pos += 1
                continue
            if c in (" ", "\t", "\r", "\n", "(", ")", "#", '"'):
                break
            buf.append(c)
            pos += 1
        raw_tok = "".join(buf)
        for part in _split_unquoted_semicolons(raw_tok):
            args.append(struct(value = part, quoted = False, line = arg_line))
    return None, pos, line, (cmd_line, "unterminated command '('")

def _line_snippet(lines, line_num):
    """Returns a trimmed single-line snippet at 1-based `line_num`."""
    if line_num < 1 or line_num > len(lines):
        return ""
    snippet = lines[line_num - 1].strip()
    if len(snippet) > 120:
        return snippet[:117] + "..."
    return snippet

def _parse_cmake_statements(text):
    """Parses CMake text into a list of statement structs or a syntax error."""
    lines = text.splitlines()
    n = len(text)
    pos = 0
    line = 1
    stmts = []
    for _ in range(n + 1):
        pos, line, err = _skip_ws_and_comments(text, pos, line)
        if err:
            return struct(statements = stmts, error = err, lines = lines)
        if pos >= n:
            break
        cmd_line = line
        ident_start = pos
        for _ in range(n - pos + 1):
            if pos < n and _is_ident_char(text[pos]):
                pos += 1
            else:
                break
        cmd_name = text[ident_start:pos]
        if not cmd_name:
            return struct(
                statements = stmts,
                error = (cmd_line, "unexpected token near '%s'" % _line_snippet(lines, cmd_line)),
                lines = lines,
            )
        pos, line, err = _skip_ws_and_comments(text, pos, line)
        if err:
            return struct(statements = stmts, error = err, lines = lines)
        if pos >= n or text[pos] != "(":
            return struct(
                statements = stmts,
                error = (cmd_line, "expected '(' after '%s'" % cmd_name),
                lines = lines,
            )
        args, pos, line, aerr = _read_command_args(text, pos + 1, line, cmd_line)
        if aerr:
            return struct(statements = stmts, error = aerr, lines = lines)
        stmts.append(struct(
            name = cmd_name.lower(),
            raw_name = cmd_name,
            line = cmd_line,
            args = args,
            snippet = _line_snippet(lines, cmd_line),
        ))
    return struct(statements = stmts, error = None, lines = lines)

def _expand_vars(value, vars_map):
    """Substitutes known `${VAR}` references up to a fixed depth."""
    current = value
    for _ in range(8):
        out = []
        idx = 0
        changed = False
        n = len(current)
        for _ in range(n + 1):
            if idx >= n:
                break
            open_pos = current.find("${", idx)
            if open_pos < 0:
                out.append(current[idx:])
                break
            out.append(current[idx:open_pos])
            close_pos = current.find("}", open_pos + 2)
            if close_pos < 0:
                out.append(current[open_pos:])
                break
            inner = current[open_pos + 2:close_pos]
            if "${" in inner or inner not in vars_map:
                # Try resolving nested `${...}` first on next pass, or leave unresolved.
                out.append(current[open_pos:close_pos + 1])
            else:
                out.append(vars_map[inner])
                changed = True
            idx = close_pos + 1
        updated = "".join(out)
        if not changed or updated == current:
            return updated
        current = updated
    return current

def _has_unresolved_expr(value):
    return "${" in value or "$ENV{" in value or "$<" in value

def _is_test_block_args(args):
    """Whether an `if(...)` / `elseif(...)` condition guards a test block."""
    joined = " ".join([a.value.lower() for a in args])
    if "include_" in joined and "_tests" in joined:
        return True
    if "build_testing" in joined or "enable_testing" in joined or "enable_tests" in joined:
        return True
    return False

def _unsupported_msg(plugin, cmake_path, line, reason, snippet, platform = "windows"):
    if platform == "linux":
        return (
            'Flutter plugin "%s": %s:%d uses %s (%s), which rules_flutter cannot ' +
            "statically resolve from CMake. Map pkg-config dependencies with " +
            "`flutter.linux_pkg_config(modules = {...})`, replace the " +
            "plugin's BUILD file with an overlay (`flutter.plugin_overlays`), " +
            'or omit the plugin with `flutter_linux_app(exclude_plugins = ["%s"])`.'
        ) % (plugin, cmake_path, line, reason, snippet, plugin)
    return (
        'Flutter plugin "%s": %s:%d uses %s (%s), which rules_flutter cannot ' +
        "statically resolve from CMake. Override link libraries with " +
        '`flutter.pub(windows_plugin_link_libs = {"%s": [...]})`, replace ' +
        "the plugin's BUILD file with an overlay (`flutter.plugin_overlays`), " +
        'or omit the plugin with `flutter_windows_app(exclude_plugins = ["%s"])`.'
    ) % (plugin, cmake_path, line, reason, snippet, plugin, plugin)

def _state_unsupported(state, line, reason, snippet):
    state.unsupported.append(_unsupported_msg(
        state.plugin,
        state.cmake_path,
        line,
        reason,
        snippet,
        platform = state.platform,
    ))

def _strip_lib_suffix(name):
    if len(name) > 4 and name.lower().endswith(".lib"):
        return name[:-4]
    return name

def _is_ignored_link_lib(stem_lower, internal_targets):
    if stem_lower == "flutter":
        return True
    if stem_lower.startswith("flutter_wrapper_"):
        return True
    if stem_lower.startswith("gtest") or stem_lower.startswith("gmock"):
        return True
    if stem_lower in internal_targets:
        return True
    return False

def _check_nuget_mention(stmt):
    """Detects NuGet mentions in command names or arguments."""
    if "nuget" in stmt.name:
        return True
    for arg in stmt.args:
        if "nuget" in arg.value.lower():
            return True
    return False

def _handle_project(state, stmt):
    if stmt.args:
        proj = _expand_vars(stmt.args[0].value, state.vars)
        if proj and not _has_unresolved_expr(proj):
            state.vars["PROJECT_NAME"] = proj

def _handle_set(state, stmt):
    if not stmt.args:
        return
    var_name = _expand_vars(stmt.args[0].value, state.vars)
    if not var_name or _has_unresolved_expr(var_name):
        return
    raw_vals = [a.value for a in stmt.args[1:]]

    # Drop trailing PARENT_SCOPE / CACHE ... / FORCE modifiers for simple tracking.
    vals = []
    for val in raw_vals:
        if val in ("PARENT_SCOPE", "CACHE", "FORCE"):
            break
        vals.append(_expand_vars(val, state.vars))
    if not vals:
        state.vars[var_name] = ""
    elif len(vals) == 1:
        state.vars[var_name] = vals[0]
    else:
        state.vars[var_name] = ";".join(vals)

def _handle_list(state, stmt):
    """Tracks `list(APPEND|PREPEND <var> ...)`, as the `flutter create` plugin template's `PLUGIN_SOURCES`."""
    if len(stmt.args) < 2 or stmt.args[0].value not in ("APPEND", "PREPEND"):
        return
    var_name = _expand_vars(stmt.args[1].value, state.vars)
    if not var_name or _has_unresolved_expr(var_name):
        return
    vals = [_expand_vars(a.value, state.vars) for a in stmt.args[2:]]
    old = [state.vars[var_name]] if state.vars.get(var_name, "") else []
    items = old + vals if stmt.args[0].value == "APPEND" else vals + old
    state.vars[var_name] = ";".join(items)

def _cmake_base_dir(cmake_path):
    """Returns the parent directory of `cmake_path` relative to the package root."""
    norm = cmake_path.replace("\\", "/")
    slash = norm.rfind("/")
    if slash <= 0:
        return ""
    return norm[:slash]

def _normalize_cmake_path(base_dir, raw_path):
    """Normalizes a CMake source/include path relative to the plugin package root.

    Args:
        base_dir: Directory containing `CMakeLists.txt` (e.g. `"linux"` or `"windows"`).
        raw_path: Expanded CMake path token.

    Returns:
        `struct(path, outside_package)`: `path` is package-relative (`"."` for the
        package root itself) when `outside_package` is `False`.
    """
    p = raw_path.replace("\\", "/")
    if not p:
        return struct(path = "", outside_package = False)
    if p.startswith("/") or (len(p) >= 2 and p[1] == ":" and p[0].isalpha()):
        return struct(path = "", outside_package = True)
    stack = [seg for seg in base_dir.split("/") if seg and seg != "."]
    for seg in p.split("/"):
        if not seg or seg == ".":
            continue
        if seg == "..":
            if not stack:
                return struct(path = "", outside_package = True)
            stack.pop()
        else:
            stack.append(seg)
    return struct(path = "/".join(stack) if stack else ".", outside_package = False)

def _is_in_platform_dir(norm_path, base_dir):
    """Whether `norm_path` stays inside `base_dir` (e.g. `linux/...`)."""
    if not base_dir:
        return False
    return norm_path == base_dir or norm_path.startswith(base_dir + "/")

def _path_ext_lower(path):
    """Lowercase file extension without leading dot, or `""`."""
    slash = path.rfind("/")
    leaf = path[slash + 1:] if slash >= 0 else path
    dot = leaf.rfind(".")
    if dot < 0 or dot == len(leaf) - 1:
        return ""
    return leaf[dot + 1:].lower()

def _parent_dir(norm_path):
    slash = norm_path.rfind("/")
    if slash <= 0:
        return "."
    return norm_path[:slash]

def _append_unique(items, seen, value):
    if value not in seen:
        seen[value] = True
        items.append(value)

def _expand_stmt_args(args, vars_map):
    """Expands variables in statement args, splitting unquoted `;` list items."""
    out = []
    for arg in args:
        expanded = _expand_vars(arg.value, vars_map)
        parts = _split_unquoted_semicolons(expanded) if not arg.quoted else [expanded]
        for part in parts:
            stripped = part.strip()
            if stripped:
                out.append(struct(value = stripped, line = arg.line))
    return out

def _handle_add_library(state, stmt):
    if not stmt.args:
        return
    tokens = _expand_stmt_args(stmt.args, state.vars)
    if not tokens:
        return
    arg_vals = [t.value for t in tokens]
    if "IMPORTED" in arg_vals:
        _state_unsupported(state, stmt.line, "an imported CMake target", stmt.snippet)
        return
    if "ALIAS" in arg_vals:
        return
    target = tokens[0].value
    if _has_unresolved_expr(target):
        _state_unsupported(state, stmt.line, "an unresolved CMake variable in add_library", stmt.snippet)
        return
    state.plugin_targets[target] = True
    state.plugin_targets_lower[target.lower()] = True
    if "INTERFACE" in arg_vals:
        return

    for tok in tokens[1:]:
        val = tok.value
        if val in _ADD_LIBRARY_MODE_KEYWORDS:
            continue
        if _has_unresolved_expr(val):
            _state_unsupported(
                state,
                tok.line,
                "an unresolved CMake expression '%s' in add_library" % val,
                stmt.snippet,
            )
            continue
        resolved = _normalize_cmake_path(state.base_dir, val)
        if resolved.outside_package:
            _state_unsupported(
                state,
                tok.line,
                "a path outside the package (%s) in add_library" % val,
                stmt.snippet,
            )
            continue
        norm_path = resolved.path
        if not norm_path or _is_in_platform_dir(norm_path, state.base_dir):
            continue
        ext = _path_ext_lower(norm_path)
        if ext in _DESKTOP_SRC_EXTS:
            _append_unique(state.outside_srcs, state.seen_outside_srcs, norm_path)
            parent = _parent_dir(norm_path)
            if parent != "." and not _is_in_platform_dir(parent, state.base_dir):
                _append_unique(state.outside_hdr_dirs, state.seen_outside_hdr_dirs, parent)
        elif ext in _DESKTOP_HDR_EXTS:
            parent = _parent_dir(norm_path)
            if parent != "." and not _is_in_platform_dir(parent, state.base_dir):
                _append_unique(state.outside_hdr_dirs, state.seen_outside_hdr_dirs, parent)
            else:
                _append_unique(state.outside_hdrs, state.seen_outside_hdrs, norm_path)

def _is_pkg_config_include_var(token):
    """Whether `token` is a `${<PREFIX>_INCLUDE_DIRS}`-style pkg-config output variable."""
    if not (token.startswith("${") and token.endswith("}")):
        return False
    inner = token[2:-1]
    for suffix in _PKG_CONFIG_INCLUDE_SUFFIXES:
        if inner.endswith(suffix):
            return True
    return False

def _handle_target_include_directories(state, stmt):
    """Collects `PRIVATE`/`PUBLIC` include dirs inside the package and diagnoses invalid paths."""
    if not stmt.args:
        return
    target = _expand_vars(stmt.args[0].value, state.vars)
    if _has_unresolved_expr(target):
        _state_unsupported(
            state,
            stmt.line,
            "an unresolved target '%s' in target_include_directories" % stmt.args[0].value,
            stmt.snippet,
        )
        return
    if not _is_known_plugin_target(state, target):
        return

    default_inc = (state.base_dir + "/include") if state.base_dir else "include"
    scope = ""
    for tok in _expand_stmt_args(stmt.args[1:], state.vars):
        val = tok.value
        if val in _INCLUDE_SCOPE_KEYWORDS:
            scope = val
            continue
        if val in _INCLUDE_MODIFIER_KEYWORDS:
            continue
        if state.platform == "linux" and _is_pkg_config_include_var(val):
            continue
        if _has_unresolved_expr(val):
            _state_unsupported(
                state,
                tok.line,
                "an unresolved CMake expression '%s' in target_include_directories" % val,
                stmt.snippet,
            )
            continue
        resolved = _normalize_cmake_path(state.base_dir, val)
        if resolved.outside_package:
            _state_unsupported(
                state,
                tok.line,
                "a path outside the package (%s) in target_include_directories" % val,
                stmt.snippet,
            )
            continue
        if scope in ("PRIVATE", "PUBLIC") and resolved.path:
            if resolved.path != default_inc:
                _append_unique(state.extra_includes, state.seen_extra_includes, resolved.path)
            if resolved.path != "." and not _is_in_platform_dir(resolved.path, state.base_dir):
                _append_unique(state.outside_hdr_dirs, state.seen_outside_hdr_dirs, resolved.path)

def _handle_set_target_properties(state, stmt):
    for arg in stmt.args:
        if arg.value.startswith("IMPORTED_"):
            _state_unsupported(state, stmt.line, "an imported target property (%s)" % arg.value, stmt.snippet)
            return

def _handle_include(state, stmt):
    if not stmt.args:
        return
    mod = _expand_vars(stmt.args[0].value, state.vars)
    mod_lower = mod.lower()
    if mod_lower == "fetchcontent" or "fetchcontent" in mod_lower:
        _state_unsupported(state, stmt.line, "FetchContent", stmt.snippet)
        return
    if mod in _SAFE_INCLUDE_MODULES:
        return
    _state_unsupported(state, stmt.line, "external CMake include(%s)" % mod, stmt.snippet)

def _handle_file(state, stmt):
    if stmt.args and stmt.args[0].value.upper() in ("DOWNLOAD", "UPLOAD", "ARCHIVE_EXTRACT"):
        _state_unsupported(state, stmt.line, "file(%s)" % stmt.args[0].value.upper(), stmt.snippet)

def _strip_pkg_config_version(spec):
    """Extracts the pkg-config module name before any version constraint operator."""
    cut = -1
    for op in (">=", "<=", "=", ">", "<"):
        idx = spec.find(op)
        if idx >= 0 and (cut < 0 or idx < cut):
            cut = idx
    if cut >= 0:
        return spec[:cut].strip()
    return spec.strip()

def _ends_with_pkg_config_op(tok):
    """Returns True when `tok` ends with a trailing pkg-config version operator."""
    for op in (">=", "<=", "=", ">", "<"):
        if tok.endswith(op):
            return True
    return False

def _handle_pkg_check_modules(state, stmt, is_conditional):
    """Extracts pkg-config module names from a `pkg_check_modules(...)` call."""
    if len(stmt.args) < 2:
        return
    prefix = _expand_vars(stmt.args[0].value, state.vars)
    if prefix and not _has_unresolved_expr(prefix):
        state.pkg_prefixes[prefix] = True

    tokens = []
    for arg in stmt.args[1:]:
        expanded = _expand_vars(arg.value, state.vars)
        parts = _split_unquoted_semicolons(expanded) if not arg.quoted else [expanded]
        for part in parts:
            stripped = part.strip()
            if stripped:
                tokens.append(stripped)

    is_required = "REQUIRED" in tokens
    is_required_call = is_required and not is_conditional
    skip_next_version = False
    for tok in tokens:
        if skip_next_version:
            skip_next_version = False
            continue
        if tok in _PKG_CONFIG_KEYWORDS:
            continue
        if tok in (">=", "<=", "=", ">", "<"):
            skip_next_version = True
            continue
        if _ends_with_pkg_config_op(tok):
            skip_next_version = True
        if _has_unresolved_expr(tok):
            if is_required_call:
                _state_unsupported(
                    state,
                    stmt.line,
                    "an unresolved CMake expression '%s' in pkg_check_modules" % tok,
                    stmt.snippet,
                )
            else:
                state.notes.append(
                    'Flutter plugin "%s": %s:%d optionally checks unresolved pkg-config expression "%s".' % (
                        state.plugin,
                        state.cmake_path,
                        stmt.line,
                        tok,
                    ),
                )
            continue
        mod_name = _strip_pkg_config_version(tok)
        if not mod_name or mod_name in _LINUX_BASELINE_PKG_CONFIG_MODULES:
            continue
        if is_required_call:
            if mod_name not in state.seen_modules:
                state.seen_modules[mod_name] = True
                state.modules.append(mod_name)
        elif mod_name not in state.seen_optional:
            state.seen_optional[mod_name] = True
            state.optional_modules.append(mod_name)
            state.notes.append(
                'Flutter plugin "%s": %s:%d optionally checks pkg-config module "%s".' % (
                    state.plugin,
                    state.cmake_path,
                    stmt.line,
                    mod_name,
                ),
            )

def _is_pkg_config_link_var(token):
    """Whether `token` is a `${<PREFIX>_LIBRARIES}`-style pkg-config output variable."""
    if not (token.startswith("${") and token.endswith("}")):
        return False
    inner = token[2:-1]
    for suffix in _PKG_CONFIG_VAR_SUFFIXES:
        if inner.endswith(suffix):
            return True
    return False

def _handle_linux_target_link_libraries(state, stmt):
    """Validates `target_link_libraries(...)` on Linux without rejecting `PkgConfig::*`."""
    if not stmt.args:
        return
    target = _expand_vars(stmt.args[0].value, state.vars)
    if _has_unresolved_expr(target):
        _state_unsupported(
            state,
            stmt.line,
            "an unresolved target '%s' in target_link_libraries" % stmt.args[0].value,
            stmt.snippet,
        )
        return
    match_target = _is_known_plugin_target(state, target)
    for arg in stmt.args[1:]:
        expanded = _expand_vars(arg.value, state.vars)
        parts = _split_unquoted_semicolons(expanded) if not arg.quoted else [expanded]
        for part in parts:
            if not part or part in _IGNORED_LINK_KEYWORDS:
                continue
            if part.startswith("PkgConfig::") or _is_pkg_config_link_var(part):
                continue
            if _has_unresolved_expr(part):
                _state_unsupported(
                    state,
                    arg.line,
                    "an unresolved CMake expression '%s' in target_link_libraries" % part,
                    stmt.snippet,
                )
                continue
            if "::" in part:
                _state_unsupported(
                    state,
                    arg.line,
                    "an imported target '%s' in target_link_libraries" % part,
                    stmt.snippet,
                )
                continue
            if not match_target:
                continue

def _record_link_token(state, token, line, snippet):
    """Processes one expanded token from `target_link_libraries(...)`."""
    if not token:
        return
    if token in _IGNORED_LINK_KEYWORDS:
        return
    if _has_unresolved_expr(token):
        _state_unsupported(state, line, "an unresolved CMake expression '%s' in target_link_libraries" % token, snippet)
        return
    if "::" in token:
        _state_unsupported(state, line, "an imported target '%s' in target_link_libraries" % token, snippet)
        return
    if "/" in token or "\\" in token:
        _state_unsupported(state, line, "a library path '%s' in target_link_libraries" % token, snippet)
        return
    if token.startswith("-"):
        _state_unsupported(state, line, "a linker flag '%s' in target_link_libraries" % token, snippet)
        return
    stem = _strip_lib_suffix(token)
    if not stem:
        return
    stem_lower = stem.lower()
    if _is_ignored_link_lib(stem_lower, state.plugin_targets_lower):
        return
    if stem_lower not in state.seen_libs_lower:
        state.seen_libs_lower[stem_lower] = True
        state.libs.append(stem)

def _is_known_plugin_target(state, target):
    if target in state.plugin_targets:
        return True
    if not state.plugin_targets:
        if "PLUGIN_NAME" in state.vars and target == state.vars["PLUGIN_NAME"]:
            return True
        if "PROJECT_NAME" in state.vars and target == state.vars["PROJECT_NAME"] + "_plugin":
            return True
        if target in ("${PLUGIN_NAME}", state.plugin + "_plugin"):
            return True
    return False

def _handle_target_link_libraries(state, stmt):
    if not stmt.args:
        return
    target = _expand_vars(stmt.args[0].value, state.vars)
    if _has_unresolved_expr(target):
        _state_unsupported(
            state,
            stmt.line,
            "an unresolved target '%s' in target_link_libraries" % stmt.args[0].value,
            stmt.snippet,
        )
        return

    # If `add_library` targets exist and this target is not among them, skip collecting
    # its libs (for example a non-test auxiliary target), though unresolved vars on it
    # above still diagnose clearly. Actually, check resolved items when target matches:
    match_target = _is_known_plugin_target(state, target)
    for arg in stmt.args[1:]:
        expanded = _expand_vars(arg.value, state.vars)
        parts = _split_unquoted_semicolons(expanded) if not arg.quoted else [expanded]
        for part in parts:
            if not part:
                continue
            if not match_target:
                # Even on non-matched targets outside test blocks, surface unresolved/imported refs.
                if _has_unresolved_expr(part) or "::" in part:
                    _record_link_token(state, part, arg.line, stmt.snippet)
                continue
            _record_link_token(state, part, arg.line, stmt.snippet)

def _run_cmake_pass(plugin, content, cmake_path, platform):
    """Shared CMakeLists.txt statement walker for Windows and Linux plugin readers."""
    parsed = _parse_cmake_statements(content)
    if parsed.error:
        err_line, err_msg = parsed.error
        return struct(
            error = True,
            unsupported = [
                _unsupported_msg(
                    plugin,
                    cmake_path,
                    err_line,
                    "CMake syntax error (%s)" % err_msg,
                    _line_snippet(parsed.lines, err_line),
                    platform = platform,
                ),
            ],
            state = None,
        )

    state = struct(
        plugin = plugin,
        cmake_path = cmake_path,
        base_dir = _cmake_base_dir(cmake_path),
        platform = platform,
        vars = {"CMAKE_CURRENT_SOURCE_DIR": "."},
        plugin_targets = {},
        plugin_targets_lower = {},
        libs = [],
        seen_libs_lower = {},
        pkg_prefixes = {},
        modules = [],
        seen_modules = {},
        optional_modules = [],
        seen_optional = {},
        notes = [],
        unsupported = [],
        outside_srcs = [],
        seen_outside_srcs = {},
        outside_hdrs = [],
        seen_outside_hdrs = {},
        outside_hdr_dirs = [],
        seen_outside_hdr_dirs = {},
        extra_includes = [],
        seen_extra_includes = {},
    )
    if_stack = []

    for stmt in parsed.statements:
        cmd = stmt.name
        if cmd == "if":
            in_test = bool(if_stack and if_stack[-1]) or _is_test_block_args(stmt.args)
            if_stack.append(in_test)
            continue
        if cmd == "elseif":
            if if_stack:
                parent_test = len(if_stack) > 1 and if_stack[-2]
                if_stack[-1] = parent_test or _is_test_block_args(stmt.args)
            continue
        if cmd == "else":
            # Keep parent test state (if inside an outer test block, remain in test).
            continue
        if cmd == "endif":
            if if_stack:
                if_stack.pop()
            continue

        if if_stack and if_stack[-1]:
            # Ignore everything inside test blocks (`if(${include_..._tests})`).
            continue

        if cmd.startswith("fetchcontent_"):
            _state_unsupported(state, stmt.line, "FetchContent", stmt.snippet)
            continue
        if _check_nuget_mention(stmt):
            _state_unsupported(state, stmt.line, "NuGet", stmt.snippet)
            continue
        if platform == "linux" and cmd == "find_package":
            pkg_name = _expand_vars(stmt.args[0].value, state.vars).lower() if stmt.args else ""
            if pkg_name == "pkgconfig":
                continue
            if if_stack or not any([a.value == "REQUIRED" for a in stmt.args]):
                state.notes.append(
                    'Flutter plugin "%s": %s:%d optionally calls find_package(%s).' % (
                        plugin,
                        cmake_path,
                        stmt.line,
                        stmt.args[0].value if stmt.args else "",
                    ),
                )
                continue
        if cmd in _UNSUPPORTED_COMMANDS:
            _state_unsupported(state, stmt.line, _UNSUPPORTED_COMMANDS[cmd], stmt.snippet)
            continue

        if cmd == "project":
            _handle_project(state, stmt)
        elif cmd == "set":
            _handle_set(state, stmt)
        elif cmd == "list":
            _handle_list(state, stmt)
        elif cmd == "add_library":
            _handle_add_library(state, stmt)
        elif cmd == "target_include_directories":
            _handle_target_include_directories(state, stmt)
        elif cmd == "set_target_properties":
            _handle_set_target_properties(state, stmt)
        elif cmd == "include":
            _handle_include(state, stmt)
        elif cmd == "file":
            _handle_file(state, stmt)
        elif platform == "linux" and cmd == "pkg_check_modules":
            _handle_pkg_check_modules(state, stmt, is_conditional = bool(if_stack))
        elif cmd == "target_link_libraries":
            if platform == "linux":
                _handle_linux_target_link_libraries(state, stmt)
            else:
                _handle_target_link_libraries(state, stmt)

    return struct(error = False, unsupported = state.unsupported, state = state)

def _compact_dir_list(dirs):
    """Drops subdirectories already covered by an ancestor directory in `dirs`."""
    out = []
    for d in dirs:
        covered = False
        for other in dirs:
            if other != d and d.startswith(other + "/"):
                covered = True
                break
        if not covered:
            out.append(d)
    return out

def _outside_hdrs_without_globbed_dirs(hdrs, hdr_dirs):
    """Excludes explicit headers already matched by `outside_hdr_dirs` globs."""
    out = []
    for h in hdrs:
        covered = False
        for d in hdr_dirs:
            if h.startswith(d + "/"):
                covered = True
                break
        if not covered:
            out.append(h)
    return out

def read_windows_cmake(plugin, content, cmake_path = "windows/CMakeLists.txt"):
    """Parses a Windows plugin's `CMakeLists.txt` for link libs and outside sources.

    Args:
        plugin: Pub package name of the plugin, used in diagnostics.
        content: Raw UTF-8 text of `windows/CMakeLists.txt`.
        cmake_path: Package-relative path shown in unsupported diagnostics.

    Returns:
        `struct(libs, unsupported, targets, outside_srcs, outside_hdrs,
        outside_hdr_dirs, extra_includes)`:
        - `libs`: `list[str]` of deduplicated literal system library stems
          (optional `.lib` stripped), excluding `flutter`, `flutter_wrapper_*`,
          `gtest*`, `gmock*`, and any test blocks.
        - `unsupported`: `list[str]` of diagnostic messages for constructs that
          could not be statically resolved outside test blocks. Empty when clean.
        - `targets`: `list[str]` of discovered non-imported plugin CMake target names.
        - `outside_srcs`: `list[str]` of package-relative C/C++ source paths outside
          `windows/` listed in `add_library`.
        - `outside_hdrs`: `list[str]` of package-relative headers outside `windows/`
          not covered by `outside_hdr_dirs` (e.g. headers at package root).
        - `outside_hdr_dirs`: `list[str]` of package-relative folders outside
          `windows/` containing outside sources/headers or `PRIVATE`/`PUBLIC` includes.
        - `extra_includes`: `list[str]` of package-relative `PRIVATE`/`PUBLIC`
          `target_include_directories` entries distinct from `windows/include`.
    """
    if not content:
        return struct(
            libs = [],
            unsupported = [],
            targets = [],
            outside_srcs = [],
            outside_hdrs = [],
            outside_hdr_dirs = [],
            extra_includes = [],
        )
    res = _run_cmake_pass(plugin, content, cmake_path, "windows")
    if res.error:
        return struct(
            libs = [],
            unsupported = res.unsupported,
            targets = [],
            outside_srcs = [],
            outside_hdrs = [],
            outside_hdr_dirs = [],
            extra_includes = [],
        )
    state = res.state
    hdr_dirs = _compact_dir_list(state.outside_hdr_dirs)
    return struct(
        libs = state.libs,
        unsupported = state.unsupported,
        targets = state.plugin_targets.keys(),
        outside_srcs = state.outside_srcs,
        outside_hdrs = _outside_hdrs_without_globbed_dirs(state.outside_hdrs, hdr_dirs),
        outside_hdr_dirs = hdr_dirs,
        extra_includes = state.extra_includes,
    )

def read_linux_cmake(plugin, content, cmake_path = "linux/CMakeLists.txt"):
    """Parses a Linux plugin's `CMakeLists.txt` for `pkg_check_modules` and outside sources.

    Skips baseline GTK3 libraries (`gtk+-3.0`, `glib-2.0`, `gio-2.0`) and
    allows `find_package(PkgConfig ...)` and `PkgConfig::*` link targets.
    Non-`REQUIRED` `pkg_check_modules` calls and calls inside `if()` fallback
    blocks are recorded as `optional_modules` / `notes` rather than errors.

    Args:
        plugin: Pub package name of the plugin, used in diagnostics.
        content: Raw UTF-8 text of `linux/CMakeLists.txt`.
        cmake_path: Package-relative path shown in unsupported diagnostics.

    Returns:
        `struct(modules, optional_modules, notes, unsupported, targets,
        outside_srcs, outside_hdrs, outside_hdr_dirs, extra_includes)`.
    """
    if not content:
        return struct(
            modules = [],
            optional_modules = [],
            notes = [],
            unsupported = [],
            targets = [],
            outside_srcs = [],
            outside_hdrs = [],
            outside_hdr_dirs = [],
            extra_includes = [],
        )
    res = _run_cmake_pass(plugin, content, cmake_path, "linux")
    if res.error:
        return struct(
            modules = [],
            optional_modules = [],
            notes = [],
            unsupported = res.unsupported,
            targets = [],
            outside_srcs = [],
            outside_hdrs = [],
            outside_hdr_dirs = [],
            extra_includes = [],
        )
    state = res.state
    hdr_dirs = _compact_dir_list(state.outside_hdr_dirs)
    return struct(
        modules = state.modules,
        optional_modules = [m for m in state.optional_modules if m not in state.seen_modules],
        notes = state.notes,
        unsupported = state.unsupported,
        targets = state.plugin_targets.keys(),
        outside_srcs = state.outside_srcs,
        outside_hdrs = _outside_hdrs_without_globbed_dirs(state.outside_hdrs, hdr_dirs),
        outside_hdr_dirs = hdr_dirs,
        extra_includes = state.extra_includes,
    )
