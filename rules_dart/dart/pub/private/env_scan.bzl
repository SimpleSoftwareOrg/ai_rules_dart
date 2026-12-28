"""Static scanner for Dart `fromEnvironment` and `hasEnvironment` reads.

Repository rules call `scan_lib_env_keys(ctx)` after unpacking or linking a
package's sources to collect the literal environment keys its `lib/**/*.dart`
files read (`String.fromEnvironment`, `int.fromEnvironment`,
`bool.fromEnvironment`, `bool.hasEnvironment`). Any non-literal, computed,
interpolated or torn-off use falls back safely to `["*"]`.
"""

visibility(["//dart/..."])

_MAX_LIB_SCAN_STEPS = 100000

_SIMPLE_ESCAPES = {
    "\\": "\\",
    "'": "'",
    '"': '"',
    "$": "$",
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "b": "\b",
    "f": "\f",
    "v": "\v",
}

def _is_ws(ch):
    return ch == " " or ch == "\t" or ch == "\r" or ch == "\n"

def _is_ident_char(ch):
    return (
        ("a" <= ch and ch <= "z") or
        ("A" <= ch and ch <= "Z") or
        ("0" <= ch and ch <= "9") or
        ch == "_" or
        ch == "$"
    )

def _min_hit(hits):
    """Returns `(best_index, best_tag)` for non-negative hits, or `(-1, None)`."""
    best = -1
    tag = None
    for idx, name in hits:
        if idx >= 0 and (best < 0 or idx < best):
            best = idx
            tag = name
    return best, tag

def _skip_block_comment(text, start):
    """Skips past nested `/* ... */` starting after the opening `/*`."""
    n = len(text)
    depth = 1
    p = start
    for _ in range(n + 1):
        open_idx = text.find("/*", p)
        close_idx = text.find("*/", p)
        if close_idx < 0:
            return n
        if open_idx >= 0 and open_idx < close_idx:
            depth += 1
            p = open_idx + 2
        else:
            depth -= 1
            p = close_idx + 2
            if depth == 0:
                return p
    return n

def _skip_ws_and_comments(text, start):
    """Skips whitespace and Dart line/block comments forward from `start`."""
    n = len(text)
    p = start
    for _ in range(n + 1):
        if p >= n:
            return n
        ch = text[p]
        if _is_ws(ch):
            p += 1
        elif ch == "/" and p + 1 < n and text[p + 1] == "/":
            nl = text.find("\n", p + 2)
            p = n if nl < 0 else nl + 1
        elif ch == "/" and p + 1 < n and text[p + 1] == "*":
            p = _skip_block_comment(text, p + 2)
        else:
            return p
    return p

def _skip_ws_backwards(text, start, comment_ends):
    """Returns index just past the last non-ws/comment char before `start`, or 0."""
    p = start
    for _ in range(start + 1):
        if p <= 0:
            return 0
        if p in comment_ends:
            p = comment_ends[p]
        elif _is_ws(text[p - 1]):
            p -= 1
        else:
            return p
    return 0

def _prev_dot_receiver(text, kw_idx, comment_ends):
    """Returns the receiver identifier before `.` preceding `kw_idx`, or `""`."""
    p = _skip_ws_backwards(text, kw_idx, comment_ends)
    if p <= 0 or text[p - 1] != ".":
        return ""
    p = _skip_ws_backwards(text, p - 1, comment_ends)
    end = p
    for _ in range(end + 1):
        if p <= 0 or not _is_ident_char(text[p - 1]):
            break
        p -= 1
    return text[p:end]

def _read_plain_string_literal(text, start):
    """Parses a non-interpolated Dart string literal at `start`.

    Returns `(decoded_value, end_index)` or `None` if `start` does not begin a
    plain string literal (including interpolated or unrecognized-escape strings).
    """
    n = len(text)
    if start >= n:
        return None
    raw = False
    q_idx = start
    if text[start] == "r" and start + 1 < n and text[start + 1] in ("'", '"'):
        raw = True
        q_idx = start + 1
    elif text[start] not in ("'", '"'):
        return None

    quote = text[q_idx]
    triple = q_idx + 3 <= n and text[q_idx:q_idx + 3] == quote * 3
    close = quote * 3 if triple else quote
    body_start = q_idx + len(close)
    if triple and body_start < n:
        if text[body_start:body_start + 2] == "\r\n":
            body_start += 2
        elif text[body_start] == "\n":
            body_start += 1

    if raw:
        end = text.find(close, body_start)
        if end < 0:
            return None
        return text[body_start:end], end + len(close)

    chunks = []
    p = body_start
    for _ in range(n - body_start + 1):
        close_idx = text.find(close, p)
        if close_idx < 0:
            return None
        esc_idx = text.find("\\", p)
        dollar_idx = text.find("$", p)
        if dollar_idx >= 0 and dollar_idx < close_idx and (esc_idx < 0 or dollar_idx < esc_idx):
            return None
        if esc_idx < 0 or esc_idx > close_idx:
            chunks.append(text[p:close_idx])
            return "".join(chunks), close_idx + len(close)
        chunks.append(text[p:esc_idx])
        if esc_idx + 1 >= n:
            return None
        esc = text[esc_idx + 1]
        if esc not in _SIMPLE_ESCAPES:
            return None
        chunks.append(_SIMPLE_ESCAPES[esc])
        p = esc_idx + 2
    return None

def scan_dart_env_keys(text):
    """Scans one Dart source file for `fromEnvironment` and `hasEnvironment` reads.

    Ignores comments and string literal bodies while still scanning inside
    `${...}` string interpolations. Recognizes literal
    `String.fromEnvironment`, `int.fromEnvironment`, `bool.fromEnvironment`,
    and `bool.hasEnvironment` calls. Any non-literal, computed, interpolated, or
    torn-off call returns `["*"]`.

    Args:
      text: Dart source file text.

    Returns:
      `["*"]` if any non-literal/dynamic read is found, else a sorted list of
      unique literal key strings.
    """
    if "fromEnvironment" not in text and "hasEnvironment" not in text:
        return []

    n = len(text)
    in_string = False
    str_raw = False
    str_close = ""
    interp_stack = []
    brace_depth = 0
    pos = 0
    keys = {}
    comment_ends = {}

    for _ in range(n + 1):
        if pos >= n:
            break
        if in_string:
            if str_raw:
                end = text.find(str_close, pos)
                if end < 0:
                    break
                pos = end + len(str_close)
                in_string = False
                continue
            best, tag = _min_hit([
                (text.find(str_close, pos), "close"),
                (text.find("\\", pos), "esc"),
                (text.find("$", pos), "dollar"),
            ])
            if best < 0:
                break
            if tag == "close":
                pos = best + len(str_close)
                in_string = False
            elif tag == "esc":
                pos = best + 2
            elif best + 1 < n and text[best + 1] == "{":
                interp_stack.append((str_close, brace_depth))
                brace_depth = 0
                in_string = False
                pos = best + 2
            else:
                pos = best + 1
            continue

        hits = [
            (text.find("/", pos), "slash"),
            (text.find("'", pos), "sq"),
            (text.find('"', pos), "dq"),
            (text.find("fromEnvironment", pos), "from"),
            (text.find("hasEnvironment", pos), "has"),
        ]
        if interp_stack:
            hits.append((text.find("{", pos), "lbrace"))
            hits.append((text.find("}", pos), "rbrace"))
        best, tag = _min_hit(hits)
        if best < 0:
            break

        if tag == "slash":
            if best + 1 < n and text[best + 1] == "/":
                nl = text.find("\n", best + 2)
                end_c = n if nl < 0 else nl
                comment_ends[end_c] = best
                pos = end_c if nl < 0 else nl + 1
            elif best + 1 < n and text[best + 1] == "*":
                end_c = _skip_block_comment(text, best + 2)
                comment_ends[end_c] = best
                pos = end_c
            else:
                pos = best + 1
        elif tag == "sq" or tag == "dq":
            q = text[best]
            is_raw = best > 0 and text[best - 1] == "r" and (best == 1 or not _is_ident_char(text[best - 2]))
            triple = best + 3 <= n and text[best:best + 3] == q * 3
            str_close = q * 3 if triple else q
            str_raw = is_raw
            in_string = True
            pos = best + len(str_close)
        elif tag == "lbrace":
            brace_depth += 1
            pos = best + 1
        elif tag == "rbrace":
            if brace_depth == 0:
                str_close, brace_depth = interp_stack.pop()
                str_raw = False
                in_string = True
            else:
                brace_depth -= 1
            pos = best + 1
        else:
            kw = "fromEnvironment" if tag == "from" else "hasEnvironment"
            end_kw = best + len(kw)
            if (best > 0 and _is_ident_char(text[best - 1])) or (end_kw < n and _is_ident_char(text[end_kw])):
                pos = end_kw
                continue
            recv = _prev_dot_receiver(text, best, comment_ends)
            expected = ("String", "int", "bool") if tag == "from" else ("bool",)
            if recv not in expected:
                pos = end_kw
                continue
            open_idx = _skip_ws_and_comments(text, end_kw)
            if open_idx >= n or text[open_idx] != "(":
                return ["*"]
            arg_idx = _skip_ws_and_comments(text, open_idx + 1)
            lit = _read_plain_string_literal(text, arg_idx)
            if lit == None:
                return ["*"]
            key, after_lit = lit
            after_ws = _skip_ws_and_comments(text, after_lit)
            if after_ws >= n or text[after_ws] not in (",", ")"):
                return ["*"]
            keys[key] = True
            pos = after_lit

    return sorted(keys.keys())

def scan_lib_env_files(ctx, root = ""):
    """The env reads of each `lib/**/*.dart` file in a repository directory.

    Args:
      ctx: A `repository_ctx` supporting `ctx.path` and `ctx.read`.
      root: Optional package subdirectory (`""` for repository root).

    Returns:
      A dict from the path of each file that reads the environment, below
      `root`, to what `scan_dart_env_keys` finds in it. `lib` itself maps to
      `["*"]` when it holds more files than one scan reads.
    """
    lib_dir = ctx.path("lib" if not root else root + "/lib")
    if not lib_dir.exists or not lib_dir.is_dir:
        return {}

    found = {}
    stack = [(lib_dir, "lib")]
    for _ in range(_MAX_LIB_SCAN_STEPS):
        if not stack:
            break
        current, rel = stack.pop()
        for entry in sorted(current.readdir(), key = lambda e: str(e)):
            path = rel + "/" + entry.basename
            if entry.is_dir:
                stack.append((entry, path))
            elif entry.basename.endswith(".dart"):
                keys = scan_dart_env_keys(ctx.read(entry, watch = "no"))
                if keys:
                    found[path] = keys
    if stack:
        found["lib"] = ["*"]
    return found

def merge_file_env_keys(files):
    """The env keys a package reads, from what `scan_lib_env_files` returns.

    Args:
      files: The dict `scan_lib_env_files` returns.

    Returns:
      `["*"]` if any file has a non-literal/dynamic read, else the sorted list
      of literal environment keys read across the files.
    """
    keys = {key: True for of_file in files.values() for key in of_file}
    return ["*"] if "*" in keys else sorted(keys)

def scan_lib_env_keys(ctx, root = ""):
    """Scans all `lib/**/*.dart` files in a repository directory for env reads.

    Args:
      ctx: A `repository_ctx` supporting `ctx.path` and `ctx.read`.
      root: Optional package subdirectory (`""` for repository root).

    Returns:
      `["*"]` if any file has a non-literal/dynamic read, else the sorted list
      of literal environment keys read across `lib/**/*.dart`.
    """
    return merge_file_env_keys(scan_lib_env_files(ctx, root))

def _word_at(text, start):
    end = start
    for _ in range(len(text) - start):
        if not _is_ident_char(text[end]):
            break
        end += 1
    return text[start:end]

def needs_other_files(text):
    """Whether a Dart file has an `import`, an `export` or a `part`, or may have one.

    Directives come before every declaration, so what follows the `library`
    directive, if there is one, decides. Whatever is not plainly the start of
    a declaration counts as one: an annotation may belong to a directive.

    Args:
      text: Dart source file text.

    Returns:
      A bool.
    """
    at = _skip_ws_and_comments(text, 0)
    if _word_at(text, at) == "library":
        end = text.find(";", at)
        if end < 0 or "/" in text[at:end]:
            return True
        at = _skip_ws_and_comments(text, end + 1)
    return at < len(text) and _word_at(text, at) in ("", "augment", "export", "import", "library", "part")

def dep_env_bzl_label(dep_label):
    """Maps a generated spoke/explicit/SCC dependency label to its `env_keys.bzl`.

    Args:
      dep_label: A Bazel dependency label string.

    Returns:
      `"@repo//:env_keys.bzl"` for single-`@` repository labels whose target
      sits at the repo root (`@repo` or `@repo//:target`), or `None` for
      canonical `@@...` workspace path labels or sub-package targets.
    """
    if not dep_label.startswith("@") or dep_label.startswith("@@"):
        return None
    repo, sep, rest = dep_label.partition("//")
    if sep and not rest.startswith(":"):
        return None
    return repo + "//:env_keys.bzl"

def dep_env_bzl_labels(dep_labels):
    """Maps a list of dependency labels to `env_keys.bzl` labels, or `None`.

    Args:
      dep_labels: List of Bazel dependency label strings.

    Returns:
      List of unique `"@repo//:env_keys.bzl"` strings in sorted order when every
      dependency supports `env_keys.bzl`, or `None` if any dependency cannot be
      mapped (causing the caller to fall back safely to `["*"]`).
    """
    seen = {}
    for dep in dep_labels:
        env_label = dep_env_bzl_label(dep)
        if env_label == None:
            return None
        seen[env_label] = True
    return sorted(seen.keys())

def make_spoke_env_keys_bzl(own_keys, dep_env_labels = [], force_wildcard = False):
    """Generates `env_keys.bzl` content for a spoke or merged SCC repository.

    Args:
      own_keys: Sorted list of keys scanned from the spoke's own sources, or
        `["*"]`.
      dep_env_labels: List of `.bzl` labels (each exporting `ENV_KEYS`) for the
        spoke's dependencies, or `None` when a dependency has no `env_keys.bzl`
        (which forces `["*"]`).
      force_wildcard: When True, emit `ENV_KEYS = ["*"]` directly.

    Returns:
      Starlark file text defining `ENV_KEYS`.
    """
    if force_wildcard or "*" in own_keys or dep_env_labels == None:
        return "# Generated by pub repository rule.\nENV_KEYS = [\"*\"]\n"
    if not dep_env_labels:
        return "# Generated by pub repository rule.\nENV_KEYS = %s\n" % repr(sorted(own_keys))

    loads = ['load("@rules_dart//dart/internal:utils.bzl", "merge_env_keys")']
    vars_list = []
    for i, label in enumerate(dep_env_labels):
        var = "_DEP_%d" % i
        loads.append('load(%s, %s = "ENV_KEYS")' % (json.encode(label), var))
        vars_list.append(var)
    return (
        "# Generated by pub repository rule.\n" +
        "\n".join(loads) +
        "\n\nENV_KEYS = merge_env_keys(%s, [%s])\n" % (repr(sorted(own_keys)), ", ".join(vars_list))
    )
