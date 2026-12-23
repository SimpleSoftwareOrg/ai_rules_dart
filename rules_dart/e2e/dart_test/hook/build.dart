// Hands over a library the package ships. Written without `package:hooks`,
// which this workspace does not have: a hook reads and writes plain JSON.
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final config = args.singleWhere((arg) => arg.startsWith('--config='));
  final input =
      jsonDecode(File(config.substring('--config='.length)).readAsStringSync())
          as Map<String, Object?>;
  final library = File('${input['package_root']}/prebuilt_library.txt');
  File(input['out_file']! as String).writeAsStringSync(
    jsonEncode({
      'timestamp': '2026-01-01 00:00:00.000',
      'status': 'success',
      'dependencies': [library.path],
      'assets': [
        {
          'type': 'code_assets/code',
          'encoding': {
            'id': 'package:root_package/library.dart',
            'link_mode': {'type': 'dynamic_loading_bundle'},
            'file': library.path,
          },
        },
      ],
    }),
  );
}
