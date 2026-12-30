"""Where a Maven artifact of the pin is fetched from.

The pin records, per artifact, the addresses of the repository Gradle resolved it from (the first
one Gradle used, one address per file name the repository may publish it under). The sha256 of the
pin decides what is accepted, so where the bytes come from cannot change what is built, and a list
of addresses is a list of places to ask in order: Bazel's downloader goes to the next address when one
fails after its own retries (a `429 Too Many Requests` included).

An artifact that Gradle took from Maven Central gets Google's mirror of Central after each Central
address. Nothing is added to the pin or to the lockfile: the addresses are derived when the
extension runs. A user adds, replaces or blocks addresses with Bazel's own downloader config
(`--downloader_config`, see docs/android-model.md), which rewrites whatever address a rule asks for.
"""

# Maven Central under the two names in use. Gradle records the address of the repository as the
# build file spells it.
_CENTRAL = [
    "https://repo.maven.apache.org/maven2/",
    "https://repo1.maven.org/maven2/",
]

# Mirrors of Maven Central that Google runs and documents, with the same layout. All 133 artifacts
# of Maven Central that the e2e pins hold have the sha256 of the pin there.
_CENTRAL_MIRRORS = [
    "https://maven-central.storage-download.googleapis.com/maven2/",
]

def workspace_urls(urls, workspace_root):
    """Turns the pin's `ws:<path>` addresses, files of the Bazel workspace, into `file:` addresses.

    Args:
      urls: the addresses the pin records.
      workspace_root: absolute path of the root of the workspace that builds.

    Returns:
      The addresses with each `ws:` one as `file://<workspace_root>/<path>`; the rest as they were.
    """
    root = workspace_root.replace("\\", "/")  # `C:/ws` is `file:///C:/ws`
    return [file_url("%s/%s" % (root.rstrip("/"), u[len("ws:"):])) if u.startswith("ws:") else u for u in urls]

_HEX = "0123456789ABCDEF"
_SAFE_PATH = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~/:@!$&'()*+,;="
_UNSAFE_ASCII = {
    " ": "%20",
    "\"": "%22",
    "#": "%23",
    "%": "%25",
    "<": "%3C",
    ">": "%3E",
    "?": "%3F",
    "[": "%5B",
    "\\": "%5C",
    "]": "%5D",
    "^": "%5E",
    "`": "%60",
    "{": "%7B",
    "|": "%7C",
    "}": "%7D",
}

def _pct(b):
    return "%" + _HEX[(b >> 4) & 0xF] + _HEX[b & 0xF]

def _pct_codepoint(cp):
    if cp < 0x80:
        return _pct(cp)
    if cp < 0x800:
        return _pct(0xC0 | (cp >> 6)) + _pct(0x80 | (cp & 0x3F))
    if cp < 0x10000:
        return _pct(0xE0 | (cp >> 12)) + _pct(0x80 | ((cp >> 6) & 0x3F)) + _pct(0x80 | (cp & 0x3F))
    return (
        _pct(0xF0 | (cp >> 18)) +
        _pct(0x80 | ((cp >> 12) & 0x3F)) +
        _pct(0x80 | ((cp >> 6) & 0x3F)) +
        _pct(0x80 | (cp & 0x3F))
    )

def file_url(path):
    """The `file:` address of an absolute path, percent-encoding reserved and non-ASCII UTF-8 bytes.

    Args:
      path: the path, also with a Windows drive.

    Returns:
      The address.
    """
    path = path.replace("\\", "/")
    out = []

    # Walk `json.encode(path)` so non-ASCII characters (and control chars) appear as `\uXXXX`
    # UTF-16 code units, which we convert to UTF-8 percent escapes without needing `ord()`.
    encoded = json.encode(path)[1:-1]
    i = 0
    n = len(encoded)
    for _ in range(n):
        if i >= n:
            break
        ch = encoded[i]
        if ch == "\\":
            nxt = encoded[i + 1] if i + 1 < n else ""
            if nxt == "u" and i + 6 <= n:
                hi = int(encoded[i + 2:i + 6], 16)
                if 0xD800 <= hi and hi <= 0xDBFF and i + 12 <= n and encoded[i + 6:i + 8] == "\\u":
                    lo = int(encoded[i + 8:i + 12], 16)
                    cp = 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00)
                    out.append(_pct_codepoint(cp))
                    i += 12
                else:
                    out.append(_pct_codepoint(hi))
                    i += 6
            elif nxt == "\"":
                out.append("%22")
                i += 2
            elif nxt == "\\":
                out.append("%5C")
                i += 2
            elif nxt == "b":
                out.append("%08")
                i += 2
            elif nxt == "f":
                out.append("%0C")
                i += 2
            elif nxt == "n":
                out.append("%0A")
                i += 2
            elif nxt == "r":
                out.append("%0D")
                i += 2
            elif nxt == "t":
                out.append("%09")
                i += 2
            else:
                out.append("%5C")
                i += 1
        elif ch in _SAFE_PATH:
            out.append(ch)
            i += 1
        elif ch in _UNSAFE_ASCII:
            out.append(_UNSAFE_ASCII[ch])
            i += 1
        else:
            fail("file_url: cannot percent-encode character %r in %r" % (ch, path))
    return "file://" + ("" if path.startswith("/") else "/") + "".join(out)

def maven_urls(urls):
    """The addresses to fetch an artifact from, in the order to try them.

    Args:
      urls: the addresses the pin records (the repository Gradle used, per published file name).

    Returns:
      The same addresses, each one of Maven Central followed by the same path on a mirror of it.
      Every other address is kept as it is.
    """
    out = []
    for url in urls:
        out.append(url)
        for central in _CENTRAL:
            if url.startswith(central):
                for mirror in _CENTRAL_MIRRORS:
                    out.append(mirror + url[len(central):])
    return [u for i, u in enumerate(out) if u not in out[:i]]

def unavailable(coordinate, file, sha256, urls):
    """The error for an artifact that no address gave, naming it, the addresses and what to do.

    Args:
      coordinate: the artifact as Gradle names it (`group:module:version`).
      file: the file name.
      sha256: the sha256 of the pin.
      urls: the addresses that were tried, in order.

    Returns:
      The message to fail with.
    """
    return (
        "android_model: cannot fetch the Maven artifact {coordinate} ({file}, sha256 {sha256}): " +
        "none of its {n} addresses gave a file with that sha256. Bazel printed each address's " +
        "answer as a WARNING above this error (429 means the server refuses too many requests, " +
        "and other bytes mean a mirror that is out of date or not a mirror).\n" +
        "Addresses tried, in order:\n{urls}\n" +
        "Try again later, or give Bazel another address for it: a downloader config " +
        "(`--downloader_config=<file>`) with a line `rewrite repo.maven.apache.org/maven2/(.*) " +
        "mirror.example.com/maven2/$1` asks your mirror for what Maven Central would give, or a " +
        "directory of files named as above (`--distdir=<dir>`). Whatever address answers, the " +
        "pin decides what is accepted: the sha256 above."
    ).format(
        coordinate = coordinate,
        file = file,
        sha256 = sha256,
        n = len(urls),
        urls = "\n".join(["  " + u for u in urls]),
    )

def local_file_differs(path, sha256, pin_command, problem):
    """The error for a `.jar` or `.aar` of the checkout that is not the one the pin was written with.

    Args:
      path: the file as the pin names it.
      sha256: the sha256 of the pin.
      pin_command: the command that writes the pin again.
      problem: what is wrong with the file there now.

    Returns:
      The message to fail with.
    """
    return ("android_model: %s %s; the pin was written with the file of sha256 %s. Bring that file back, or pin again and commit the result: `%s`" %
            (path, problem, sha256, pin_command))
