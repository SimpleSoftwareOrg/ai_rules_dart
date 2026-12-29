# Writing an upgrade entry

The folders `rules_dart` and `rules_flutter` beside this file hold one file for each breaking change that has no
release yet. After the release of a module, its entries move to the top of the breaking changes in
[docs/upgrading.md](../../upgrading.md), with the version and the module in their titles.

A commit marked breaking (`!` in its subject, see `AGENTS.md`) must add its entry in the same commit: the
`PR commit messages` check fails a pull request with one that does not (`.github/upgrade_entry.sh`). Any other
change that people have to know about before they upgrade can have an entry too.

Add `<module>/<short-name>.md` in this form. The title names neither the module nor a version. All three
paragraphs must be there; add code and a `buildozer` command where they help.

````markdown
### `dart_library.old_name` is now `new_name`

**Who is affected:** every `dart_library` that sets `old_name`.

**Before / after:**

```starlark
dart_library(name = "lib", old_name = "x")  # before
dart_library(name = "lib", new_name = "x")  # after
```

**What to do:**

```sh
buildozer 'rename old_name new_name' //...:%dart_library
```
````

- Write links as whole addresses: the text moves to another folder.
- Keep the name of a file that a release has until the entry is on the page: under a new name it counts as new.
- A change in both modules has a file in each folder, because the modules release apart. Each says what changes
  for the users of that module.
- `python3 -I .github/upgrade_entries.py check` checks the form; the commit hook runs it.
