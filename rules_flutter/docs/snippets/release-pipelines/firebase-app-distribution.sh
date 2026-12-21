# Status: not tested
firebase appdistribution:distribute build/app/outputs/flutter-apk/app-release.apk \
  --app "$FIREBASE_ANDROID_APP_ID" \
  --groups "qa-testers"

firebase appdistribution:distribute bazel-bin/my_app_ios_release.ipa \
  --app "$FIREBASE_IOS_APP_ID" \
  --groups "qa-testers"
