import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

// The plugins are only in the app's Dart graph; nothing here talks to Firebase or to Maps.
// ignore: unused_element
Future<void> _unused() async {
  await Firebase.initializeApp();
  const GoogleMap(initialCameraPosition: CameraPosition(target: LatLng(0, 0)));
}

void main() {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('ios_mixed'),
    ),
  );
}
