import 'package:defined/defined.dart';
import 'package:direct/direct.dart';
import 'package:direct_import/direct_import.dart';
import 'package:flutter/material.dart';
import 'package:left_out/left_out.dart';
import 'package:left_out_stub/left_out_stub.dart';
import 'package:locked_reader/locked_reader.dart';
import 'package:locked_user/locked_user.dart';
import 'package:plain/plain.dart';
import 'package:through_barrel/through_barrel.dart';
import 'package:version/version.dart';

void main() {
  debugPrint(
    '${directFlavor()} $throughBarrel $lockedReader ${lockedUser()} '
    '$versionName $defined $stubFlavor $importedFlavor',
  );
  runApp(const MaterialApp(home: Row(children: [PlainLabel(), WhereLabel()])));
}
