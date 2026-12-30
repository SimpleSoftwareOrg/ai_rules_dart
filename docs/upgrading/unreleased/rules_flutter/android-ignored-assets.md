### Android: hidden files in the asset folders stay out of the app

**Who is affected:**

- an Android app that has one of the files below in an Android asset folder: `android/app/src/main/assets`, that of a
  library, or an AAR that Gradle takes from a repository;
- a native app that takes a Flutter module's AAR from a repository, if the module's `pubspec.yaml` lists such a file,
  for example `.env`: for the native app the module's assets are assets of an AAR;
- an app that sets `ignoreAssetsPattern` in its Gradle file.

A Flutter app is not affected in what its own `pubspec.yaml` lists: a `.env` there stays in the app. Nor is an AAR
that `aars` of `flutter_android_app` names: all its assets stay in, though Gradle would filter them.

**Before / after:** the APK and the app bundle held every file of these folders. Now they leave out what Gradle leaves
out:

- files and folders whose name starts with a dot: `.env`, `.gitkeep`, `.DS_Store`, `.well-known/`;
- folders whose name starts with `_`: `_drafts/`;
- `*~`, `*.scc`, `CVS`, `thumbs.db` and `picasa.ini`.

So a file like `.env` in such a folder **was in the apps built before**. If it holds a secret, take the secret as known
to others and replace it.

**What to do:** nothing, if you want the app that Gradle makes. If the app reads one of these files, name the patterns
yourself in the app's Gradle file, for example `android/app/build.gradle.kts`. Your list replaces the whole list
above. This one keeps `.env` and `_drafts/`:

```kotlin
android {
    androidResources {
        ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:!CVS:!thumbs.db:!picasa.ini:!*~"
    }
}
```

Then pin again (`bazel run //:android_pin`). Also pin again if your Gradle file has such a list already. A file of a
library also has to pass the patterns of the library's own Gradle file.
