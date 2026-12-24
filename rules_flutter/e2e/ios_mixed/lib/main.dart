import 'dart:ffi';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:sum_ffi/sum_ffi.dart';

// The plugins are only in the app's Dart graph; nothing here talks to Firebase or to Maps.
// ignore: unused_element
Future<void> _unused() async {
  await Firebase.initializeApp();
  const GoogleMap(initialCameraPosition: CameraPosition(target: LatLng(0, 0)));
}

void main() {
  // As `flutter_pty` opens it; a call would start a process.
  final bool pty = DynamicLibrary.open('flutter_pty.framework/flutter_pty')
      .providesSymbol('pty_create');
  debugPrint('ios_mixed: flavor $appFlavor, sum ${sum(40, 2)}, pty $pty');
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('ios_mixed'),
    ),
  );
}
