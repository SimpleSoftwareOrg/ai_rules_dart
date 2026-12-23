// Hands over a data file the package ships, as `build.dart` does a library.
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final config = args.singleWhere((arg) => arg.startsWith('--config='));
  final input =
      jsonDecode(File(config.substring('--config='.length)).readAsStringSync())
          as Map<String, Object?>;
  final file = File('${input['package_root']}/prebuilt_library.txt');
  File(input['out_file']! as String).writeAsStringSync(
    jsonEncode({
      'timestamp': '2026-01-01 00:00:00.000',
      'status': 'success',
      'dependencies': [file.path],
      'assets': [
        {
          'type': 'data_assets/data',
          'encoding': {
            'package': 'root_package',
            'name': 'prebuilt.txt',
            'file': file.path,
          },
        },
      ],
    }),
  );
}
