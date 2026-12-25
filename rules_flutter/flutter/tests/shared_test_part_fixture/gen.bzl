"""Generates N trivial Dart library sources under `lib/`."""

def gen_dart_srcs(name, count):
    files = []
    for i in range(count):
        out = "lib/f%d.dart" % i
        native.genrule(
            name = "%s_f%d" % (name, i),
            outs = [out],
            cmd = "echo 'int f%d() => %d;' > $@" % (i, i),
            tags = ["manual"],
        )
        files.append(out)
    return files
