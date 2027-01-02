// Compiles libraries with the SDK's own `dartdevc` to a web module directory:
// `<name>.js`, its source map and `index.json`.
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final values = <String, List<String>>{};
  final uris = <String>[];
  for (var i = 0; i < args.length; i++) {
    if (args[i].startsWith('--')) {
      values.putIfAbsent(args[i], () => []).add(args[++i]);
    } else {
      uris.add(args[i]);
    }
  }
  final sdk = values['--sdk']!.single;
  final name = values['--name']!.single;
  final output = values['--output']!.single;
  final packages = values['--packages']!.single;
  final exe = Platform.isWindows ? '.exe' : '';
  final script = File('$output/$name.js');
  final result = Process.runSync('$sdk/bin/dartaotruntime$exe', [
    '$sdk/bin/snapshots/dartdevc_aot.dart.snapshot',
    '--modules=ddc',
    '--canary',
    '--enable-asserts',
    '--summarize',
    '--packages=$packages',
    '--dart-sdk-summary=$sdk/lib/_internal/ddc_outline.dill',
    '--multi-root-scheme=org-dartlang-app',
    for (final String root in values['--root']!) '--multi-root=$root',
    for (final String outline in values['--summary'] ?? <String>[])
      '--summary=$outline=${outline.split('/').last.split('.').first}',
    '--module-name=$name',
    '-o',
    script.path,
    ...uris,
  ]);
  if (result.exitCode != 0) {
    stderr.write('${result.stdout}${result.stderr}');
    exitCode = result.exitCode;
    return;
  }
  File('$output/$name.dill').renameSync(values['--outline']!.single);

  final text = script.readAsStringSync();
  List<String> named(String call) =>
      {for (final m in RegExp('$call\\("([^"]+)"').allMatches(text)) m[1]!}
          .toList();
  final libraries = named('defineLibrary');
  File('$output/index.json').writeAsStringSync(
    jsonEncode({
      'files': [
        {
          'path': '$name.js',
          'libraries': libraries,
          'imports': [
            for (final String uri in named('importLibrary'))
              if (!libraries.contains(uri)) uri,
          ],
        },
      ],
    }),
  );

  // The stock compiler names a source by its path from the script; a module
  // names it by its URI, which does not depend on the machine.
  final map = File('${script.path}.map');
  final config =
      jsonDecode(File(packages).readAsStringSync()) as Map<String, dynamic>;
  final configUri = File(packages).absolute.uri;
  final roots = <String, String>{
    for (final Map<String, dynamic> package
        in (config['packages'] as List<dynamic>).cast<Map<String, dynamic>>())
      _directory(configUri.resolve(_slash(package['rootUri'] as String)))
              .resolve(package['packageUri'] as String)
              .path:
          'package:${package['name']}/',
    for (final String root in values['--root']!)
      Directory(root).absolute.uri.normalizePath().path:
          'org-dartlang-root:///',
  };
  final longestFirst = roots.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final content = jsonDecode(map.readAsStringSync()) as Map<String, dynamic>;
  content['sources'] = [
    for (final String source in (content['sources'] as List<dynamic>).cast())
      _named(script.absolute.uri.resolve(source).path, roots, longestFirst),
  ];
  map.writeAsStringSync(jsonEncode(content));
}

String _slash(String uri) => uri.endsWith('/') ? uri : '$uri/';

Uri _directory(Uri uri) => uri.normalizePath();

String _named(String path, Map<String, String> roots, List<String> order) {
  for (final root in order) {
    if (path.startsWith(root)) {
      return roots[root]! + path.substring(root.length);
    }
  }
  return path;
}
