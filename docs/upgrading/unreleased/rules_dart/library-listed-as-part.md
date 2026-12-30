### A file that lists a web-only library as its part always fails the build

**Who is affected:** a workspace with a Dart file that has a `part 'x.dart';` line by mistake, where `x.dart` has no
`part of` line and cannot be compiled for the target, for example because it imports `dart:js_interop` and the build is
for the VM. Nothing changes when the listed file compiles for the target: that was an error already.

In a package of another repository, such as one from pub, the file with the mistake is left out, and only a program that
imports it fails. A module of your own under `local_path_override` counts as another repository too, so its mistake is
not reported until a program imports the file.

**Before / after:** the build failed or passed by the order of the two file names. When it passed, the file with the
mistake was left out without a word, as if it were web-only. Now it fails in both orders, with the error that `dart`
gives, and a line that says why the listed file does not compile:

```
org-dartlang-root:///lib/n.dart:1:6: Error: Can't use 'org-dartlang-root:///lib/x.dart' as a part, because it has no 'part of' declaration.
org-dartlang-root:///lib/x.dart cannot be compiled for the target, and a library that compiles names it: compile error: org-dartlang-root:///lib/x.dart:1:8: Error: Dart library 'dart:js_interop' is not available on this platform.
```

**What to do:** import the file instead of listing it, or delete the `part` line. If it is meant to be a part, add
`part of 'n.dart';` to it and move its imports to the library.
