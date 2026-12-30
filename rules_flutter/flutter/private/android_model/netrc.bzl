"""The login a `.netrc` has for the server of a Maven artifact.

Bazel reads the user's `.netrc` for a download of a rule only when a downloader config rewrote the
address. A credential helper (`--credential_helper`) works without the rule's help. The functions of
`@bazel_tools//tools/build_defs/repo:utils.bzl` read the file as well, but they stop at a word they do
not know, and their error prints that word: a piece of the password when it holds a blank. They also
give the login of `default` to every server, and any login over plain http. Here a file of any content is
read, nothing of it is ever printed, and a server gets a login only when the file names it, over https
(on this machine also over http).
"""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "use_netrc")

visibility(["//flutter/..."])

def netrc_logins(text):
    """The logins of a `.netrc`, by server.

    Args:
      text: the content of the file.

    Returns:
      A dict from the name of a `machine` to its `login` and `password`, as `use_netrc` takes it.
    """
    logins = {}
    current = {}
    key = None
    macro = False  # `macdef` lasts until an empty line
    for line in text.splitlines():
        if macro:
            macro = bool(line.strip())
            continue
        if line.startswith("#"):
            continue
        for word in line.replace("\t", " ").split(" "):
            if not word or macro:
                continue
            if key == "machine":
                current = {}
                logins[word] = current
            elif key:
                current[key] = word
            if key:
                key = None
            elif word == "default":
                current = {}
            elif word == "macdef":
                macro = True
            elif word in ["machine", "login", "password", "account"]:
                key = word
    return logins

def login_urls(urls):
    """Those of `urls` a login may go to: over https, or to a server on this machine.

    Args:
      urls: addresses.

    Returns:
      The addresses, in their order.
    """
    out = []
    for url in urls:
        scheme, _, rest = url.partition("://")
        server = rest.partition("/")[0].partition(":")[0]
        if scheme == "https" or (scheme == "http" and server in ["localhost", "127.0.0.1"]):
            out.append(url)
    return out

def netrc_auth(ctx, urls):
    """The `auth` argument of a download: the logins the user's `.netrc` has for the servers of `urls`.

    The file is not watched: Bazel would write its digest beside the fetched artifact and into the
    repository contents cache, and the digest of a file with one short password gives it away. So an
    artifact that is there is not fetched again when the file changes, and a failed fetch, which Bazel
    keeps nowhere, reads the file as it is then.

    Args:
      ctx: the repository_ctx of the download.
      urls: the addresses of the download.

    Returns:
      A dict from an address to its login; empty without a file or a login in it.
    """
    env = ctx.os.environ
    path = env.get("NETRC")
    if not path:
        home = env.get("USERPROFILE" if ctx.os.name.startswith("windows") else "HOME")
        path = home + "/.netrc" if home else None
    if not path or not ctx.path(path).exists:
        return {}
    logins = netrc_logins(ctx.read(path, watch = "no"))
    return use_netrc({server: login for server, login in logins.items() if "password" in login}, login_urls(urls), {})
