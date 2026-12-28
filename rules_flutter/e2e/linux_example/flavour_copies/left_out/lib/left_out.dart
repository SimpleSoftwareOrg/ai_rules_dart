import 'package:flutter/widgets.dart';
import 'package:left_out/src/stub.dart'
    if (dart.library.js_interop) 'package:left_out/src/web.dart';
import 'package:left_out_stub/plain.dart';

/// A label that says where the app runs.
class WhereLabel extends StatelessWidget {
  /// The label.
  const WhereLabel({super.key});

  @override
  Widget build(BuildContext context) => const Text('$whereItRuns $plainNumber');
}
