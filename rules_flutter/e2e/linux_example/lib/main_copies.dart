import 'package:defined/defined.dart';
import 'package:direct/direct.dart';
import 'package:flutter/material.dart';
import 'package:locked_reader/locked_reader.dart';
import 'package:locked_user/locked_user.dart';
import 'package:plain/plain.dart';
import 'package:through_barrel/through_barrel.dart';
import 'package:version/version.dart';

void main() {
  debugPrint(
    '${directFlavor()} $throughBarrel $lockedReader ${lockedUser()} '
    '$versionName $defined',
  );
  runApp(const MaterialApp(home: PlainLabel()));
}
