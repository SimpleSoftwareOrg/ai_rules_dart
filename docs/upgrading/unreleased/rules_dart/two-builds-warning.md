### A program with two builds of one library prints a warning

**Who is affected:** a `dart_binary`, `dart_test`, or Flutter program whose dependency graph reaches the same library
in two configurations with the same outline but different code (for example, when a transition changes an option on one
path to the library). Programs from sources, web programs, and libraries in the shared base of tests are not covered.

**Before / after:** the linker kept the build that came first in `deps` and dropped the other without saying anything.
Now it compares the two builds and prints a warning naming the library, the folder of each build, and a `bazel cquery`
command to find the path that changes the options:

```text
WARNING: //app:main uses a library in two builds that are not the same. A program can hold only one of the two; the order of `deps` decides which.
```

The linked program does not change yet. A later minor release turns this warning into an error. Equal builds stay
silent.

**What to do:** run the `bazel cquery` command printed by the warning to find the target or attribute that changes the
options on one path, and set the option for the whole program (or remove the extra transition). More on version rules is
in [API stability](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md).
