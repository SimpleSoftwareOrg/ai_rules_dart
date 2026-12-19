// A build hook that builds nothing for these targets, as a package whose
// native code is for another OS (file_picker_writable's is for Windows
// only): the hook runs and returns no asset, and the app still builds.
import 'package:hooks/hooks.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {});
}
