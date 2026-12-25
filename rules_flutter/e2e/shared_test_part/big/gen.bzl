"""Generates the 79 companion Dart files of the `big` e2e fixture library."""

def _gen_big_sources_impl(ctx):
    outs = []
    for i in range(80):
        if i == 20:
            continue
        if i < 60:
            raw_imports = [(i + 1) % 60, (i * 7) % 60, 60 + i % 10]
        elif i < 70:
            raw_imports = [70 + i % 10]
        else:
            raw_imports = []
        imports = sorted({j: True for j in raw_imports if j != i}.keys())
        lines = ["import 'package:big/a%d.dart';" % j for j in imports]
        if i % 9 == 0:
            lines.append("import 'package:collection/collection.dart';")
        if i % 10 == 0:
            lines.append("import 'package:flutter/foundation.dart';")
        if raw_imports:
            body = "A%d().v(n - 1)" % raw_imports[0]
        else:
            body = "n"
        lines.append("class A%d { int v(int n) => n <= 0 ? %d : %s; }" % (i, i, body))
        if i % 9 == 0:
            lines.append("final eq%d = const ListEquality<int>();" % i)
        if i % 10 == 0:
            lines.append("bool debug%d() => kDebugMode;" % i)
        out = ctx.actions.declare_file("lib/a%d.dart" % i)
        ctx.actions.write(output = out, content = "\n".join(lines) + "\n")
        outs.append(out)
    return [DefaultInfo(files = depset(outs))]

gen_big_sources = rule(
    implementation = _gen_big_sources_impl,
    doc = "Generates lib/a0.dart through lib/a79.dart except the checked-in lib/a20.dart.",
)
