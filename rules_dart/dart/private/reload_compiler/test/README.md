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

Some faults need an edit of one kind, and a mixed series meets them only once in
tens of thousands of edits. `--kind=TEXT` makes only edits whose name has that
text, such as `type`, `annotation` or `"static or final"`.

## What is compared

The libraries that `main` leads to, as they were sent to the app:

- the text of every class, member, typedef and extension with its offsets and
  flags, and the sources;
- the imports, exports and the export list of every library;
- the value of every constant, field by field;
- the order of fields and classes, in which initializers run;
- references to declarations that are not in the program any more;
- at every restart, and at the end, the kernel file as the server writes it;
- the errors, by the rule below.

When an edit has errors, both compilers have to refuse it, and the reload
compiler has to tell at least one error that the stock compiler tells too: the
same problem in the same file. It is a fault if only one of them has errors, or
if the reload compiler tells only errors that the stock one does not know. What
else may differ is counted, each kind apart:

- fewer errors: the reload compiler stops at the first libraries with an error,
  so those of others come once these are right;
- more errors, which the stock compiler leaves out;
- the same errors with other places or lines of context.

Of types or constants in a circle, any name of the circle counts as the same
problem: which one a compiler tells depends on where it starts.

These may differ, and the series counts all but the last:

- the order of methods, and of the signatures that the compiler adds to an
  extension type;
- the default values of forwarders to `noSuchMethod` and of signatures that
  nobody calls: the stock compiler gives them or not, by what it compiles
  together;
- the hidden parameter for a widget's place, in a type that comes from a
  constructor (`final v = MyWidget.new`): the stock compiler has it there when
  the widget was compiled before its user;
- a cast that the VM's target writes as `t == null ? t as T : t`, made twice in
  the copy of a mixin's method when the mixin was compiled before;
- offsets of arguments and type parameters, which a kernel file does not hold.

A line to `NarrowReload.tell` is a fault too: the compiler answers a fault of
its own with a compilation of everything, which would hide it here. `--told` only
counts them, to look for silent faults behind a known one. That answer has to be
right too: with `--throws` the compiler throws on purpose in every edit, each
time at another place.

If the stock compiler crashes, which it does for a few programs in a thousand,
that program ends there, and is counted. It is also wrong at times after many
edits: it goes on with an error about an empty file that came back. So when the
two differ, a stock compiler that starts from nothing compiles the files. Only
if the reload compiler gave that very program is it a fault of the stock one. And
when only the reload compiler has errors, the stock one compiles the files with
them once more: it lets a name from two imports pass until their user is
compiled without them, and then tells the same error. Such a fault is printed
and counted, and that program ends.

After a hot restart the kernel is the stock compiler's, always: also when a rule
of the reload compiler is left out. So every program and every case ends with a
restart, and the cases without a rule may differ before one, never after it.

## What the generators make

There are two, and every other program is from the second one.

`generator.dart` gives each declaration a name of its own, and makes much of the
language:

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

`names.dart` uses few names, each many times, so an edit can change what a name
means: a member of the class, of its superclass or of an extension, or something
of one import or another:

- **Declarations**: classes with superclasses in import circles, interfaces,
  extensions of them, extension types with constant constructors or over several
  interfaces, constants that read each other, classes that are
  `vm:deeply-immutable`, things at the top level
- **Members**: fields, getters, setters and methods of the same name, static or
  not, final or not, mostly without a type of their own; `this.x` and `super.x`
  parameters
- **Uses**: reads and writes of all of these, in values without a type, in
  closures, constants and patterns
- **Edits**: one word of a member (`static`, `final`, its type, its value); a
  member in another form; a superclass, the list of interfaces; an annotation;
  `library` directives, with the same name in several libraries; `hide`
- **Widgets**: in one program of four the classes are widgets, and the compilers
  track where they are made, as for an app in debug mode

The series prints under `never` which of these a run did not make.

It does not make: conditional imports, `// @dart=` comments, augmentations, FFI
classes (there are cases with them), and what else a Flutter app adds: assets and
plugins. Whole sessions with Flutter are tested with `flutter_dev`.

## Real code

`real` makes its edits in published packages instead of random programs: code
that people wrote, with its long chains of imports, its generics and the names
that hundreds of classes share. By hand only; the first run fetches the packages
of `real_packages.bzl`, each with a fixed version and checksum:

```sh
bazel run //dart/private/reload_compiler/test:real_3.13 -- --program=state --seed=1 --edits=80
```

`--program` is one of `builders`, `state`, `data`, `markup`, `assets`, and
`flutter` with `--flutter=` and a Flutter SDK, whose `platform_strong.dill` has
to be the last `--platform`. Each is a small app over a few packages
(`real_app.dart`): eight libraries in a row that use what the packages declare,
half of it through subclasses, and have what packages seldom do, such as constant
constructors of extension types.

`real_source.dart` parses every file and finds the places, `real_edits.dart`
changes one: a declaration more, fewer, twice, with another name, type,
parameter, default, modifier, annotation or superclass, another import or export,
or only a comment. It prefers names that many files have. Two or three edits at
once are about the same names. Each edit is undone, or the next one comes on top
of it; an edit with errors is cured; and there are hot restarts and rejected edits
between them. The last line of a run is JSON: for each kind of edit and each
kind of declaration how many edits, how many with errors, how many left to the
stock way, and how many libraries each compiler compiled.

`--save=DIRECTORY` keeps every fault with the edits before it, and
`--again=DIRECTORY --shrink` makes a small program of them. `comparison`, which
CI runs, checks that every kind of edit still finds a place.

### The history of an app

`replay` shows what the compiler is worth in daily work. It takes the git
history of a Flutter app, splits each commit into the saves that a person would
make, and reloads them one after the other, each compared with stock:

```sh
bazel run //dart/private/reload_compiler/test:run_3.13 -- replay --platform=PLATFORM \
  --repository=CLONE --config=CHECKOUT/.dart_tool/package_config.json --to=COMMIT --commits=60
```

The app is cloned, and its packages fetched with `pub get`, by hand. `PLATFORM`
is the `platform_strong.dill` of a Flutter with the same Dart version. How a
commit is split is a guess, and the number of saves with errors depends on it, so
run all of `--order=careful`, `plain` and `commit`. `--daily=100` makes plain
edits instead: a changed body, text, colour or constant, another widget in
`build()`, a new field, method or parameter with its use.

Each line of the output is JSON: how many libraries each compiler compiled for
the save, and why the reload compiler went the stock way. `--alone=stock` and
`--alone=reload` run one compiler only and say what it cost.

## The files

- `program.dart`: a program as a value. `generator.dart`, `names.dart`: random
  programs and edits. The same seed gives the same ones until these change.
- `compiler.dart`, `session.dart`: one compiler and the app it feeds; the two
  side by side.
- `image.dart`: what a library is, as text, and how two programs differ.
- `series.dart`: random sessions, and making a fault smaller.
- `cases.dart`, `case_runs.dart`: small programs, each a way in which a library
  could be missed. `rules` names the rules of the compiler that a case needs:
  the test leaves each rule out (`NarrowReload.broken`) and wants to see the
  case differ. `open` marks a fault that is not cured yet: the case is run and
  reported. Once it passes the test fails, until the mark is taken away.
- `real_series.dart`, `real_app.dart`, `real_source.dart`, `real_edits.dart`,
  `real_small.dart`, `real_check.dart`: the edits of real packages.
- `real_replay.dart`, `real_history.dart`, `real_daily.dart`: the history of an
  app, and plain edits in it.
- `reload_series.dart`: the program. `launcher.dart`, `run.dart`: what starts it.

A new rule in the compiler (`NarrowReload.rules`) needs a case here that names
it: without one the test fails. `cases --broken=RULE --all` shows which of the
cases there are would do.
