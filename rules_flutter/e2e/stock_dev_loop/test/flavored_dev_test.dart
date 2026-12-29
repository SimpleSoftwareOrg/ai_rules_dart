import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:runfiles/runfiles.dart';

void main() {
  test(
    'flutter_dev_files exposes FLUTTER_APP_FLAVOR for flavor and default_flavor',
    () {
      final runfiles = Runfiles.create();

      final flavoredRecord = jsonDecode(
        File(
          runfiles.rlocation('_main/flavored_app.flutter_stock_dev.json'),
        ).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(flavoredRecord['defines'], contains('FLUTTER_APP_FLAVOR=dev'));
      expect(
        File(runfiles.rlocation('_main/flavored_app.dill')).existsSync(),
        isTrue,
      );

      expect(
        flavoredRecord['versionFile'],
        endsWith('/flavored_app.version.json'),
      );
      expect(
        jsonDecode(
          File(
            runfiles.rlocation('_main/flavored_app.version.json'),
          ).readAsStringSync(),
        ),
        <String, Object?>{'build_name': '7.8.9', 'build_number': '42'},
      );

      final defaultRecord = jsonDecode(
        File(
          runfiles.rlocation(
            '_main/flavored_default_app.flutter_stock_dev.json',
          ),
        ).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        defaultRecord['defines'],
        contains('FLUTTER_APP_FLAVOR=staging'),
      );
      expect(
        File(
          runfiles.rlocation('_main/flavored_default_app.dill'),
        ).existsSync(),
        isTrue,
      );
    },
  );
}
