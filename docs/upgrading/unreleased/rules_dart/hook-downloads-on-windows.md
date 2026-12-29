### On Windows a build hook that downloads fails unless `hook_network` lists its package

**Who is affected:** workspaces that build on Windows with a pub package whose build hook downloads (such as
`sqlite3` without a user define) and that do not list the package in `hook_network`. On Linux and macOS such a
build fails already.

**Before / after:** the hook downloaded on Windows, and nothing said so. Now its download is refused, and the
build fails with the same message as on the other systems: "The build hook of package:sqlite3 tried to
download at build time". A hook that downloads with another program (`curl`) fails with that program's error,
and the last line names `hook_network`; the cure is the same. Bazel cannot keep an action offline on Windows,
so this is a proxy that refuses connections, not a sandbox: a program that ignores proxy settings still gets
through.

**What to do:** give the package a user define that builds from source, if it has one, or list it:

```starlark
pub.from_lock(
    # ...
    hook_network = ["sqlite3"],
)
```

`flutter.pub` takes the same attribute. [Build hooks](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/pub.md)
describes both ways.
