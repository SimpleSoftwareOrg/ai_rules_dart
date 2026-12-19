import 'package:executable_defines_trimmed/trimmed_lib.dart';

Future<void> main() async {
  print('$trimmedA ${await compute()}');
}
