# dart_package_old_layout

`app/` has BUILD files left from the per-directory layout of rules_dart before
1.0, with Dart rules: `lib/`, `lib/src/` and `bin/`. Gazelle writes no file and
exits 1. The message lists the three files, the `rm` command that deletes them
and `# gazelle:dart_per_directory`, which keeps the old layout. `lib/assets/`
has a BUILD file without Dart rules: it stops nothing.
