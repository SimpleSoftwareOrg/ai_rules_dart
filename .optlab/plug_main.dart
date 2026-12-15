import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// Parity probe: what the plugins report, written to %PARITY_OUT% as JSON.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final out = <String, Object?>{};
  Future<void> probe(String k, Future<Object?> Function() f) async {
    try {
      out[k] = await f();
    } catch (e) {
      out[k] = 'ERROR: $e';
    }
  }

  await probe('support', () async => (await getApplicationSupportDirectory()).path);
  await probe('documents', () async => (await getApplicationDocumentsDirectory()).path);
  await probe('info', () async {
    final i = await PackageInfo.fromPlatform();
    return {'appName': i.appName, 'packageName': i.packageName, 'version': i.version, 'buildNumber': i.buildNumber};
  });
  await probe('prefs', () async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('n', (p.getInt('n') ?? 0) + 1);
    return p.getInt('n');
  });
  await probe('canLaunch', () async => canLaunchUrl(Uri.parse('https://example.com')));
  final path = Platform.environment['PARITY_OUT'];
  if (path != null) File(path).writeAsStringSync(jsonEncode(out));
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('parity')))));
}
