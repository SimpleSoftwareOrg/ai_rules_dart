/// What a hook's environment holds so that an ordinary download fails.
///
/// `block-network` keeps an action offline where Bazel has a sandbox that can
/// do so: on Linux and macOS. On Windows it has none. There a hook that may
/// not use the network gets a proxy that refuses every connection, and the
/// clients that follow these variables (Dart's `HttpClient`, `curl`, Python,
/// Go) fail at once. It is a check, not a wall: a program that ignores the
/// variables still reaches the network.
///
/// Windows reads the names in any case, and some programs there stop at two
/// spellings of one name, so each name is here once. `curl` takes
/// `http_proxy` in lower case only.
Map<String, String> hookProxyEnvironment({
  required bool windows,
  required bool networkAllowed,
}) => {
  if (windows && !networkAllowed) ...{
    'http_proxy': _refusingProxy,
    'https_proxy': _refusingProxy,
    // A hook may talk to a server that it started itself.
    'no_proxy': 'localhost,127.0.0.1,::1',
  },
};

/// [environment] with [proxies] in place of the proxies that it names, in
/// whichever spelling. Without [proxies] it is [environment] itself.
Map<String, String> withHookProxies(
  Map<String, String> environment,
  Map<String, String> proxies,
) => proxies.isEmpty
    ? environment
    : {
        for (final MapEntry(:key, :value) in environment.entries)
          if (!proxies.containsKey(key.toLowerCase())) key: value,
        ...proxies,
      };

/// What [environment] holds for [names]. On Windows, where the names have no
/// case, the first of two spellings counts.
Map<String, String> passedEnvironment(
  Iterable<String> names,
  Map<String, String> environment, {
  required bool windows,
}) {
  final seen = <String>{};
  return {
    for (final name in names)
      if (environment[name] case final String value)
        if (seen.add(windows ? name.toLowerCase() : name)) name: value,
  };
}

/// Port 1 of this machine: no service of Windows listens there, so the
/// machine itself refuses the connection, and nothing waits for an answer.
const _refusingProxy = 'http://127.0.0.1:1';

/// The last line of a failure that shows no download in Dart's words. Another
/// program's words for one (`curl`'s, Python's) are not looked for, so the
/// line is there for every hook that `hook_network` does not list.
String hookDownloadHint(String package, {required bool networkAllowed}) =>
    networkAllowed
    ? ''
    : 'If the hook downloads something, list "$package" in `hook_network` of '
          'your `pub.from_lock` (or `flutter.pub`) tag.\n';
