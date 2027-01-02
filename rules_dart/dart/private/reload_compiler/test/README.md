# The reload compiler against the stock compiler

After an edit the reload compiler compiles only the libraries that can notice
the change. A library that it leaves out by mistake says nothing: the app just
runs old code. So this test makes random programs and random edits, lets the
SDK's own way (`stock`) and ours compile each of them in one session, and
compares the two whole programs after every edit.

`reload_series_<line>_test` is the short series of CI: fixed seeds, the fixed
cases of `cases.dart`, and checks of the test itself. Nothing in it looks at a
clock. The long series is started by hand, in `rules_dart/`:

```sh
bazel run //dart/private/reload_compiler/test:run_3.13 -- series --seed=5000 --seeds=100
```

It ends with exit code 1 after a fault, and prints for each one how to get it
again: the same command with `--seed=S --program=P --edits=E`. Add `--show` for
every edit, and `--shrink` to have everything taken out that the fault does not
need. What is left is nearly a case for `cases.dart`.

## What is compared

The libraries that `main` leads to, as they were sent to the app:

- the text of every class, member, typedef and extension with its offsets and
  flags, and the sources;
- the imports, exports and the export list of every library;
- the value of every constant, field by field;
- the order of fields and classes, in which initializers run;
- references to declarations that are not in the program any more;
- at every restart, and at the end, the kernel file as the server writes it;
- whether there are errors. Other messages for the same edit are counted.

Three things may differ, and the series counts the first two: the order of
methods; the default values of forwarders to `noSuchMethod` and of signatures
that nobody calls, which the stock compiler itself gives or not, by what it
compiles together; and offsets of arguments and type parameters, which a kernel
file does not hold.

A line to `NarrowReload.tell` is a fault too: the compiler answers a fault of
its own with a compilation of everything, which would hide it here.

If the stock compiler crashes, which it does for a few programs in a thousand,
that program ends there, and is counted. It is also wrong at times after many
edits: it goes on with an error about an empty file that came back. So when the
two differ, a stock compiler that starts from nothing compiles the files. Only
if the reload compiler gave that very program is it a fault of the stock one: it
is printed and counted, and that program ends.

## What the generator makes

- **Libraries**: two packages, parts, imports in circles, `show`, `hide`,
  prefixes, deferred imports, exports of exports
- **Declarations**: variables (also `late`), constants, functions (also `async`,
  generators, `external`), getters and setters, typedefs of classes, functions
  and records, classes (generic ones with bounds, `abstract`, `base`, `final`,
  `interface`), mixins, mixin applications, sealed classes, enums with members,
  extensions, extension types
- **Members**: fields, static ones and constants, getters and setters (also
  `covariant`), methods, operators, `call`, `noSuchMethod`, constructors:
  constant, named, redirecting, with super parameters, redirecting factories;
  names that the language calls (`iterator`, `then`), `$` names, private ones
- **Expressions**: constants and tear-offs in lists, records, maps, `identical`,
  `is` and default values; annotations; patterns; exhaustive switches; names
  only in an interpolation; members of values whose library is not imported
- **Edits**: each of these added, changed or taken away; headers of classes;
  enum values; imports and exports; comments and order; code moved to a part;
  files added, removed or lost; half a rename, with an error; two or three of
  them at once
- **Sessions**: restarts, edits that the app rejects, edits on top of errors and
  their undo, a start from a kernel file

The series prints under `never` which of these a run did not make.

It does not make: conditional imports, `// @dart=` comments, augmentations, FFI
classes, and whatever a Flutter app adds (the tracking of widget creation, asset
and plugin files). Whole sessions with Flutter are tested with `flutter_dev`.

## The files

- `program.dart`, `generator.dart`: a program as a value; random programs and
  edits. The same seed gives the same ones until the generator changes.
- `compiler.dart`, `session.dart`: one compiler and the app it feeds; the two
  side by side.
- `image.dart`: what a library is, as text, and how two programs differ.
- `series.dart`: random sessions, and making a fault smaller.
- `cases.dart`, `case_runs.dart`: small programs, each a way in which a library
  could be missed. `rules` names the rules of the compiler that a case needs:
  the test leaves each rule out (`NarrowReload.broken`) and wants to see the
  case differ. `open` marks a fault that is not cured yet: the case is run and
  reported, and fails nobody. Once it prints `CURED`, take the mark away.
- `reload_series.dart`: the program. `launcher.dart`, `run.dart`: what starts it.

A new rule in the compiler (`NarrowReload.rules`) needs a case here that names
it: without one the test fails. `cases --broken=RULE --all` shows which of the
cases there are would do.
