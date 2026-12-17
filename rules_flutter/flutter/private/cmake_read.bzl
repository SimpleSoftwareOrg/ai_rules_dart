"""Pure Starlark CMakeLists.txt reader for Flutter desktop plugins.

Parses CMake statements without I/O so both repository rules and Starlark unit
tests drive it with plain strings.

Currently extracts linked system libraries for Windows plugins (#455); the
statement parser and state dispatch are structured so future issues (#459
sources/defines/includes, #484 Linux CMake) can extend the same pass.

Outside test blocks (`if(${include_..._tests})` / `BUILD_TESTING`), constructs
the reader cannot statically resolve (unresolved `${...}` expressions,
`FetchContent`, NuGet, `find_package`, `ExternalProject_Add`, imported targets,
generator expressions, file paths) are recorded as `unsupported` diagnostic
strings rather than calling `fail()` during package loading or analysis.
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

def _unsupported_msg(plugin, cmake_path, line, reason, snippet):
    return (
        'Flutter plugin "%s": %s:%d uses %s (%s), which rules_flutter cannot ' +
        "statically resolve from CMake. Override link libraries with " +
        '`flutter.pub(windows_plugin_link_libs = {"%s": [...]})` or replace ' +
        "the plugin's BUILD file with an overlay (`flutter.plugin_overlays`)."
    ) % (plugin, cmake_path, line, reason, snippet, plugin)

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

def _handle_add_library(state, stmt):
    if not stmt.args:
        return
    arg_vals = [_expand_vars(a.value, state.vars) for a in stmt.args]
    if "IMPORTED" in arg_vals:
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            stmt.line,
            "an imported CMake target",
            stmt.snippet,
        ))
        return
    if "ALIAS" in arg_vals:
        return
    target = arg_vals[0]
    if _has_unresolved_expr(target):
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            stmt.line,
            "an unresolved CMake variable in add_library",
            stmt.snippet,
        ))
        return
    state.plugin_targets[target] = True
    state.plugin_targets_lower[target.lower()] = True

def _handle_set_target_properties(state, stmt):
    for arg in stmt.args:
        if arg.value.startswith("IMPORTED_"):
            state.unsupported.append(_unsupported_msg(
                state.plugin,
                state.cmake_path,
                stmt.line,
                "an imported target property (%s)" % arg.value,
                stmt.snippet,
            ))
            return

def _handle_include(state, stmt):
    if not stmt.args:
        return
    mod = _expand_vars(stmt.args[0].value, state.vars)
    mod_lower = mod.lower()
    if mod_lower == "fetchcontent" or "fetchcontent" in mod_lower:
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            stmt.line,
            "FetchContent",
            stmt.snippet,
        ))
        return
    if mod in _SAFE_INCLUDE_MODULES:
        return
    state.unsupported.append(_unsupported_msg(
        state.plugin,
        state.cmake_path,
        stmt.line,
        "external CMake include(%s)" % mod,
        stmt.snippet,
    ))

def _handle_file(state, stmt):
    if stmt.args and stmt.args[0].value.upper() in ("DOWNLOAD", "UPLOAD", "ARCHIVE_EXTRACT"):
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            stmt.line,
            "file(%s)" % stmt.args[0].value.upper(),
            stmt.snippet,
        ))

def _record_link_token(state, token, line, snippet):
    """Processes one expanded token from `target_link_libraries(...)`."""
    if not token:
        return
    if token in _IGNORED_LINK_KEYWORDS:
        return
    if _has_unresolved_expr(token):
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            line,
            "an unresolved CMake expression '%s' in target_link_libraries" % token,
            snippet,
        ))
        return
    if "::" in token:
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            line,
            "an imported target '%s' in target_link_libraries" % token,
            snippet,
        ))
        return
    if "/" in token or "\\" in token:
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            line,
            "a library path '%s' in target_link_libraries" % token,
            snippet,
        ))
        return
    if token.startswith("-"):
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            line,
            "a linker flag '%s' in target_link_libraries" % token,
            snippet,
        ))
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
        state.unsupported.append(_unsupported_msg(
            state.plugin,
            state.cmake_path,
            stmt.line,
            "an unresolved target '%s' in target_link_libraries" % stmt.args[0].value,
            stmt.snippet,
        ))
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

def read_windows_cmake(plugin, content, cmake_path = "windows/CMakeLists.txt"):
    """Parses a Windows plugin's `CMakeLists.txt` for linked system libraries.

    Args:
        plugin: Pub package name of the plugin, used in diagnostics.
        content: Raw UTF-8 text of `windows/CMakeLists.txt`.
        cmake_path: Package-relative path shown in unsupported diagnostics.

    Returns:
        `struct(libs, unsupported, targets)`:
        - `libs`: `list[str]` of deduplicated literal system library stems
          (optional `.lib` stripped), excluding `flutter`, `flutter_wrapper_*`,
          `gtest*`, `gmock*`, and any test blocks.
        - `unsupported`: `list[str]` of diagnostic messages for constructs that
          could not be statically resolved outside test blocks. Empty when clean.
        - `targets`: `list[str]` of discovered non-imported plugin CMake target names.
    """
    if not content:
        return struct(libs = [], unsupported = [], targets = [])

    parsed = _parse_cmake_statements(content)
    if parsed.error:
        err_line, err_msg = parsed.error
        return struct(
            libs = [],
            unsupported = [
                _unsupported_msg(
                    plugin,
                    cmake_path,
                    err_line,
                    "CMake syntax error (%s)" % err_msg,
                    _line_snippet(parsed.lines, err_line),
                ),
            ],
            targets = [],
        )

    state = struct(
        plugin = plugin,
        cmake_path = cmake_path,
        vars = {},
        plugin_targets = {},
        plugin_targets_lower = {},
        libs = [],
        seen_libs_lower = {},
        unsupported = [],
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
            state.unsupported.append(_unsupported_msg(
                plugin,
                cmake_path,
                stmt.line,
                "FetchContent",
                stmt.snippet,
            ))
            continue
        if _check_nuget_mention(stmt):
            state.unsupported.append(_unsupported_msg(
                plugin,
                cmake_path,
                stmt.line,
                "NuGet",
                stmt.snippet,
            ))
            continue
        if cmd in _UNSUPPORTED_COMMANDS:
            state.unsupported.append(_unsupported_msg(
                plugin,
                cmake_path,
                stmt.line,
                _UNSUPPORTED_COMMANDS[cmd],
                stmt.snippet,
            ))
            continue

        if cmd == "project":
            _handle_project(state, stmt)
        elif cmd == "set":
            _handle_set(state, stmt)
        elif cmd == "add_library":
            _handle_add_library(state, stmt)
        elif cmd == "set_target_properties":
            _handle_set_target_properties(state, stmt)
        elif cmd == "include":
            _handle_include(state, stmt)
        elif cmd == "file":
            _handle_file(state, stmt)
        elif cmd == "target_link_libraries":
            _handle_target_link_libraries(state, stmt)

    return struct(
        libs = state.libs,
        unsupported = state.unsupported,
        targets = state.plugin_targets.keys(),
    )
