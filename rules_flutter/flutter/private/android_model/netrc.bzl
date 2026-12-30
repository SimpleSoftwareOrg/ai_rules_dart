"""The login a `.netrc` has for the server of a Maven artifact.

Bazel reads the user's `.netrc` for a download of a rule only when a downloader config rewrote the
address. A credential helper (`--credential_helper`) works without the rule's help. Here a file of
any content is read without printing anything from it, and a server gets a login only when the file
names it (never from `default`), over https (on this machine also over http).
"""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "use_netrc")

visibility(["//flutter/..."])

_HOST_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-"
_HEX_CHARS = "0123456789abcdefABCDEF"
_DIGITS = "0123456789"
_PUBLIC_PREFIXES = (
    "https://dl.google.com/dl/android/maven2/",
    "https://repo.maven.apache.org/maven2/",
    "https://repo1.maven.org/maven2/",
    "https://maven-central.storage-download.googleapis.com/maven2/",
    "https://storage.googleapis.com/download.flutter.io/",
)

def netrc_logins(text):
    """The logins of a `.netrc`, by server (in lower case).

    Comments (`#` at the start of a line or after whitespace, except as a value) are ignored.
    A strange token outside a value refuses the entry it belongs to instead of guessing.

    Args:
      text: the content of the file.

    Returns:
      A dict from the lower-case name of a `machine` to its `login` and `password`.
    """
    logins = {}
    current = {}
    current_host = None
    key = None
    macro = False  # `macdef` lasts until an empty line
    for line in text.splitlines():
        if macro:
            macro = bool(line.strip())
            continue
        if line.lstrip().startswith("#"):
            continue
        for word in line.replace("\t", " ").split(" "):
            if not word:
                continue
            if key == "machine":
                current_host = word.lower()
                current = {}
                logins[current_host] = current
                key = None
            elif key:
                current[key] = word
                key = None
            elif word.startswith("#"):
                break
            elif word == "default":
                current_host = None
                current = {}
            elif word == "macdef":
                current_host = None
                current = {}
                macro = True
                break
            elif word in ["machine", "login", "password", "account"]:
                key = word
            else:
                # Unknown token (for example, a password with whitespace): refuse this entry.
                if current_host != None:
                    logins.pop(current_host, None)
                current_host = None
                current = {}
                break
    return logins

def _plain_url_host(url):
    """Returns `(scheme, lower_host)` for a plain `http`/`https` URL, else `(None, None)`.

    The authority runs up to the first `/`, `?`, or `#`. Any authority containing `@`, `\\`, `%`,
    or a character outside ASCII letters, digits, `.`, `-`, or a bracketed IPv6 address is rejected.
    """
    scheme, sep, rest = url.partition("://")
    if not sep:
        return None, None
    scheme = scheme.lower()
    if scheme not in ("http", "https"):
        return None, None
    authority = rest
    for delim in ("/", "?", "#"):
        authority = authority.partition(delim)[0]
    if not authority:
        return None, None
    for ch in authority.elems():
        if ch in ("@", "\\", "%"):
            return None, None
    if authority.startswith("["):
        host_part, bracket, after = authority[1:].partition("]")
        if not bracket or not host_part or ":" not in host_part:
            return None, None
        for ch in host_part.elems():
            if ch not in _HEX_CHARS and ch != ":":
                return None, None
        if after:
            if not after.startswith(":") or len(after) == 1:
                return None, None
            for ch in after[1:].elems():
                if ch not in _DIGITS:
                    return None, None
        return scheme, "[" + host_part.lower() + "]"
    host_part, colon, port = authority.partition(":")
    if not host_part:
        return None, None
    if colon:
        if not port:
            return None, None
        for ch in port.elems():
            if ch not in _DIGITS:
                return None, None
    for ch in host_part.elems():
        if ch not in _HOST_CHARS:
            return None, None
    return scheme, host_part.lower()

def login_urls(urls):
    """Those of `urls` a login may go to: plain `https`, or plain `http` on this machine.

    Args:
      urls: addresses.

    Returns:
      The addresses, in their order.
    """
    out = []
    for url in urls:
        scheme, host = _plain_url_host(url)
        if scheme == "https" or (scheme == "http" and host in ("localhost", "127.0.0.1")):
            out.append(url)
    return out

def _netrc_path(ctx):
    env = ctx.os.environ
    path = env.get("NETRC")
    if not path:
        home = env.get("USERPROFILE" if ctx.os.name.startswith("windows") else "HOME")
        path = home + "/.netrc" if home else None
    return path

def netrc_auth_with_note(ctx, urls):
    """Returns `(auth, note)` for `urls`: logins from `.netrc` and any read-failure note.

    Public Maven repositories and non-plain URLs are skipped before touching `.netrc`.
    The file is not watched: Bazel would write its digest beside the fetched artifact and into the
    repository contents cache, and the digest of a file with one short password gives it away. So an
    artifact that is there is not fetched again when the file changes, and a failed fetch, which Bazel
    keeps nowhere, reads the file as it is then.

    Args:
      ctx: the repository_ctx of the download.
      urls: the addresses of the download.

    Returns:
      A `(auth, note)` pair: `auth` is a dict from an address to its login; `note` is empty unless
      a private address wanted a login and `.netrc` could not be read.
    """
    candidates = [u for u in login_urls(urls) if not any([u.lower().startswith(p) for p in _PUBLIC_PREFIXES])]
    if not candidates:
        return {}, ""
    path = _netrc_path(ctx)
    if not path:
        return {}, ""
    p = ctx.path(path)
    if not p.exists:
        return {}, ""
    if p.is_dir:
        return {}, "%s is a directory, not a file" % path
    if "windows" not in ctx.os.name.lower() and ctx.execute(["test", "-r", path]).return_code != 0:
        return {}, "%s could not be read" % path
    logins = netrc_logins(ctx.read(path, watch = "no"))
    lower_logins = {s.lower(): login for s, login in logins.items() if "password" in login}
    auth = {}
    for url in candidates:
        _, host = _plain_url_host(url)
        if host in lower_logins:
            # Never pass a raw URL to `use_netrc`; host matching is done above in lower case.
            got = use_netrc({"lookup.invalid": lower_logins[host]}, ["https://lookup.invalid/"], {})
            if got:
                auth[url] = got["https://lookup.invalid/"]
    return auth, ""

def netrc_auth(ctx, urls):
    """The `auth` argument of a download: the logins the user's `.netrc` has for the servers of `urls`.

    Args:
      ctx: the repository_ctx of the download.
      urls: the addresses of the download.

    Returns:
      A dict from an address to its login; empty without a file or a login in it.
    """
    return netrc_auth_with_note(ctx, urls)[0]
