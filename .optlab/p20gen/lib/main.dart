// ignore: unused_import
import 'package:path_provider/path_provider.dart';
// ignore: unused_import
import 'package:shared_preferences/shared_preferences.dart';
// ignore: unused_import
import 'package:webview_flutter/webview_flutter.dart';
// ignore: unused_import
import 'package:url_launcher/url_launcher.dart';
// ignore: unused_import
import 'package:camera/camera.dart';
// ignore: unused_import
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// ignore: unused_import
import 'package:google_maps_flutter/google_maps_flutter.dart';
// ignore: unused_import
import 'package:firebase_core/firebase_core.dart';
// ignore: unused_import
import 'package:firebase_messaging/firebase_messaging.dart';
// ignore: unused_import
import 'package:image_picker/image_picker.dart';
// ignore: unused_import
import 'package:video_player/video_player.dart';
// ignore: unused_import
import 'package:connectivity_plus/connectivity_plus.dart';
// ignore: unused_import
import 'package:device_info_plus/device_info_plus.dart';
// ignore: unused_import
import 'package:package_info_plus/package_info_plus.dart';
// ignore: unused_import
import 'package:geolocator/geolocator.dart';
// ignore: unused_import
import 'package:share_plus/share_plus.dart';
// ignore: unused_import
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/widgets.dart';
import 'package:lab_objc/lab_objc.dart';
import 'package:lab_swift/lab_swift.dart';

// ignore: unused_element
Future<void> _unused() async {
  await LabSwift.platformVersion();
  await LabObjc.platformVersion();
}

void main() {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('ios_p20 0'),
    ),
  );
}
