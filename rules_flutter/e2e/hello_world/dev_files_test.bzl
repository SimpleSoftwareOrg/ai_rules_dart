"""A test that the dev loop's aspect describes an iOS app: one record, that of its application.

`flutter_dev` applies `flutter_dev_files` to the app it builds and refuses an app with no record or
with more than one below it. Through `flutter_ios_app` there were two (the application's and that of
the wrapper that passes it on), and from rules_flutter 0.40.0 the aspect failed the analysis of every
iOS app ("No attribute 'defines'").
"""

# buildifier: disable=bzl-visibility - e2e test inspects the internal dev-loop aspect directly.
load("@rules_flutter//flutter/internal:dev_files.bzl", "STOCK_DEV_GROUP", "flutter_dev_files")

def _dev_files_test_impl(ctx):
    files = getattr(ctx.attr.app[OutputGroupInfo], STOCK_DEV_GROUP).to_list()
    records = [f for f in files if f.basename.endswith(".flutter_stock_dev.json")]
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(script, """#!/bin/bash
set -o errexit -o nounset -o pipefail
records=({records})
[ "${{#records[@]}}" = 1 ] || {{ echo "FAIL: ${{#records[@]}} records of an application, not 1: ${{records[*]-}}"; exit 1; }}
record="$(cat "${{records[0]}}")"
case "$record" in *'"label":"'*'{application}"'*) ;; *) echo "FAIL: the record is not that of {application}: $record"; exit 1 ;; esac
case "$record" in *'"debug":true'*'"kernel":"'*) ;; *) echo "FAIL: not the record of a debug application with its kernel: $record"; exit 1 ;; esac
echo "one record, that of {application}: $record"
""".format(records = " ".join(['"%s"' % f.short_path for f in records]), application = ctx.attr.application), is_executable = True)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(files = records))]

dev_files_test = rule(
    implementation = _dev_files_test_impl,
    attrs = {
        "app": attr.label(aspects = [flutter_dev_files], mandatory = True, doc = "The app, as `flutter_dev` builds it."),
        "application": attr.string(mandatory = True, doc = "The label of the `flutter_application` the record must name, as `//:name`."),
    },
    test = True,
    doc = "Applies `flutter_dev_files` to `app`, as `flutter_dev` does, and checks its one application record.",
)
