/// Fetches artifacts of this folder's pin from a server on localhost that wants a login, once per way
/// to give Bazel one, and looks for the login in everything Bazel prints, records and keeps.
///
/// The logins are made up. The address of the server is in `android_model.json`.
library;

import 'dart:convert';
import 'dart:io';

const _port = 18659;

/// A server of another name, to which the first one redirects.
const _otherPort = 18660;

const _password = 'made-up-word';
const _wrong = 'other-made-up-word';
const _token = 'made-up-token';

final _good = 'Basic ${base64.encode(utf8.encode('rdf-user:$_password'))}';
final _secrets = [
  _password,
  _wrong,
  _token,
  for (final word in [_password, _wrong])
    base64.encode(utf8.encode('rdf-user:$word')),
];

final _workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY']!;
final _requests = <String>[];
var _failures = 0;

void _expect(String what, bool ok, [String detail = '']) {
  if (ok) return;
  _failures++;
  stderr.writeln('FAIL: $what\n$detail');
}

Future<void> _serve(HttpServer server, List<int> jar) async {
  await for (final request in server) {
    final header = request.headers.value('authorization');
    final login = switch (header) {
      null => 'no login',
      _ when header == _good => 'password',
      'Bearer $_token' => 'token',
      _ => 'wrong login',
    };
    final other = server.port == _otherPort;
    _requests.add(other ? '$login at the other server' : login);
    final known = login == 'password' || login == 'token';
    if (other) {
      request.response.add(jar);
    } else if (known && request.uri.path.contains('redirect_port')) {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        'location',
        'http://127.0.0.1:$_otherPort/open.jar',
      );
    } else if (known && request.uri.path.contains('redirect')) {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        'location',
        'http://localhost:$_otherPort/open.jar',
      );
    } else if (known) {
      request.response.add(jar);
    } else {
      request.response.statusCode = HttpStatus.unauthorized;
      request.response.headers.set('www-authenticate', 'Basic realm="rdf"');
    }
    await request.response.close();
  }
}

Future<ProcessResult> _bazel(List<String> args, Map<String, String> env) =>
    Process.run(
      Platform.environment['BAZEL'] ?? 'bazel',
      args,
      workingDirectory: _workspace,
      environment: env,
    );

Future<void> main() async {
  final jar = File('$_workspace/mirror/ok-1.0.jar').readAsBytesSync();
  final tmp = Directory.systemTemp.createTempSync('private_maven');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
  final other = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    _otherPort,
  );
  _serve(server, jar).ignore();
  _serve(other, jar).ignore();
  try {
    final base = (await _bazel(['info', 'output_base'], {})).stdout as String;
    final external = Directory('${base.trim()}/external');
    final contents = Directory('${base.trim()}/private_maven_contents');
    // What an earlier run fetched: links into `contents`, and their markers.
    if (contents.existsSync()) contents.deleteSync(recursive: true);
    contents.createSync();
    for (final entry in external.listSync(followLinks: false)) {
      if (entry.path.contains('am_fixture_') &&
          !entry.path.contains('am_fixture_ok')) {
        entry.deleteSync(recursive: true);
      }
    }

    Future<String> fetch(
      String name, {
      String netrc = '',
      List<String> flags = const [],
      required bool fetched,
      required List<String> requests,
    }) async {
      final file = File('${tmp.path}/netrc')..writeAsStringSync(netrc);
      final events = File('${tmp.path}/events.txt');
      _requests.clear();
      final result = await _bazel(
        [
          'build',
          '--repository_cache=',
          '--repo_contents_cache=${contents.path}',
          '--http_connector_attempts=1',
          '--build_event_text_file=${events.path}',
          ...flags,
          '@am_fixture_${name}_1.0_$name-1.0//:jar',
        ],
        {'NETRC': file.path},
      );
      final output = '${result.stdout}${result.stderr}';
      _expect(
        '$name: fetched is $fetched',
        (result.exitCode == 0) == fetched,
        output,
      );
      _expect(
        '$name: the server saw $requests',
        _requests.join(', ') == requests.join(', '),
        '$_requests',
      );
      final kept = [
        File('$_workspace/MODULE.bazel.lock'),
        events,
        for (final entry in external.listSync(followLinks: false))
          if (entry.path.contains('am_fixture_$name'))
            if (entry is Directory)
              ...entry.listSync(recursive: true).whereType<File>()
            else if (entry is File)
              entry,
        ...contents.listSync(recursive: true).whereType<File>(),
      ];
      final files = kept.where((file) => file.existsSync()).toList();
      for (final secret in _secrets) {
        _expect('$name: a login in the output', !output.contains(secret));
        for (final file in files) {
          _expect(
            '$name: a login in ${file.path}',
            !latin1.decode(file.readAsBytesSync()).contains(secret),
          );
        }
      }
      // A recorded input of a fetch is a line with the path and the digest of
      // the file. The build events name the path too, as a client variable.
      for (final kept in files.where((kept) => kept.path != events.path)) {
        _expect(
          '$name: the .netrc is recorded in ${kept.path}',
          !latin1.decode(kept.readAsBytesSync()).contains(file.path),
        );
      }
      return output;
    }

    final none = await fetch('none', fetched: false, requests: ['no login']);
    _expect(
      'the error says what to do',
      none.contains('401 Unauthorized') &&
          none.contains('#private-repositories'),
      none,
    );

    const login = 'machine 127.0.0.1 login rdf-user password';
    const elsewhere = 'machine other.example.com login x password $_wrong\n';
    await fetch(
      'netrc',
      netrc: '$elsewhere$login $_password\n',
      fetched: true,
      requests: ['password'],
    );
    // A new login does not fetch again what is there.
    await fetch(
      'netrc',
      netrc: '$login $_wrong\n',
      fetched: true,
      requests: [],
    );
    await fetch(
      'wrong',
      netrc: '$login $_wrong\n',
      fetched: false,
      requests: ['wrong login'],
    );
    // The next build reads the file again, on the same server.
    await fetch(
      'wrong',
      netrc: '$login $_password\n',
      fetched: true,
      requests: ['password'],
    );
    // A comment behind the password is ignored.
    await fetch(
      'odd',
      netrc: '$login $_password # of the team\n',
      fetched: true,
      requests: ['password'],
    );

    final helper = File('${tmp.path}/helper')
      ..writeAsStringSync(
        '#!/bin/sh\ncat > /dev/null\n'
        '''echo '{"headers":{"Authorization":["Bearer $_token"]}}'\n''',
      );
    Process.runSync('chmod', ['+x', helper.path]);
    await fetch(
      'helper',
      flags: ['--credential_helper=127.0.0.1=${helper.path}'],
      fetched: true,
      requests: ['token'],
    );
    // The helper goes first, as Bazel has it for every download.
    await fetch(
      'both',
      netrc: '$login $_password\n',
      flags: ['--credential_helper=127.0.0.1=${helper.path}'],
      fetched: true,
      requests: ['token'],
    );
    // The server sends the download on to another one, which gets no login.
    await fetch(
      'redirect_netrc',
      netrc: '$login $_password\n',
      fetched: true,
      requests: ['password', 'no login at the other server'],
    );
    await fetch(
      'redirect_helper',
      flags: ['--credential_helper=127.0.0.1=${helper.path}'],
      fetched: true,
      requests: ['token', 'no login at the other server'],
    );
    // Same host, different port: the other port gets no login.
    await fetch(
      'redirect_port',
      netrc: '$login $_password\n',
      fetched: true,
      requests: ['password', 'no login at the other server'],
    );
    // An unreadable .netrc fails with a note rather than crashing.
    final unr = File('${tmp.path}/unreadable_netrc')..writeAsStringSync('');
    Process.runSync('chmod', ['000', unr.path]);
    try {
      final unrOut = await _bazel(
        [
          'build',
          '--repository_cache=',
          '--repo_contents_cache=${contents.path}',
          '--http_connector_attempts=1',
          '@am_fixture_none_1.0_none-1.0//:jar',
        ],
        {'NETRC': unr.path},
      );
      final unrText = '${unrOut.stdout}${unrOut.stderr}';
      _expect(
        'unreadable .netrc reports note',
        unrOut.exitCode != 0 &&
            unrText.contains('The .netrc file could not be read') &&
            unrText.contains('${unr.path} could not be read'),
        unrText,
      );
    } finally {
      Process.runSync('chmod', ['600', unr.path]);
    }
    _expect(
      'the repository contents cache was in use',
      contents.listSync(recursive: true).whereType<File>().isNotEmpty,
    );
  } finally {
    await server.close(force: true);
    await other.close(force: true);
    tmp.deleteSync(recursive: true);
  }
  if (_failures > 0) exit(1);
  print('private_maven: 11 downloads ok');
}
