### Android: hidden files in the asset folders stay out of the app

**Who is affected:** an Android app that has one of these in an Android asset folder (`android/app/src/main/assets`,
or that of a library or an AAR), or that sets `ignoreAssetsPattern` in its Gradle file. Assets of `pubspec.yaml` are
not affected: a `.env` listed there stays in the app.

**Before / after:** the APK and the app bundle held every file of these folders. Now they leave out what Gradle leaves
out:

- files and folders whose name starts with a dot: `.env`, `.gitkeep`, `.DS_Store`, `.well-known/`;
- folders whose name starts with `_`: `_drafts/`;
- `*~`, `*.scc`, `CVS`, `thumbs.db` and `picasa.ini`.

So a file like `.env` in such a folder **was in the apps built before**. If it holds a secret, take the secret as known
to others and replace it.

**What to do:** nothing, if you want the app that Gradle makes. If the app reads one of these files, name the patterns
yourself in `android/app/build.gradle.kts`. Your list replaces the whole list above. This one keeps `.env` and
`_drafts/`:

```kotlin
android {
    androidResources {
        ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:!CVS:!thumbs.db:!picasa.ini:!*~"
    }
}
```

Then pin again (`bazel run //:android_pin`). Also pin again if your Gradle file has such a list already. A file of a
library also has to pass the patterns of the library's own Gradle file.
