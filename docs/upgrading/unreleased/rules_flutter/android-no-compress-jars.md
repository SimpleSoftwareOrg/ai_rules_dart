### Android: files that come from jars follow `noCompress`

**Who is affected:** an Android app with a library whose jar holds files that are no classes, for example a picture
or a model, if

- the file has an ending that Gradle never compresses, such as `.png`, `.webp`, `.mp3`, `.mp4` or `.tflite`; or
- its name ends in an entry of `androidResources.noCompress` in the app's Gradle file.

**Before / after:** these files were compressed in the APK. Now they are stored, as Gradle does it. The app reads the
same bytes as before. A stored file takes its full size, so the APK can become larger. App bundles do not change.

**What to do:** nothing, if you want the APK that Gradle makes. A test that compares the size of the APK with a fixed
number may need a new number.
