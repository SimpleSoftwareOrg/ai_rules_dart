import 'dart:io';

import 'package:flutter_doctor/doctor.dart';

Future<void> main(List<String> args) async {
  exit(await runDoctor(args));
}
