import os,random,shutil,sys
W=sys.argv[1]; N=int(sys.argv[2]); random.seed(7)
E=sys.argv[3]+'/'; WIDE=len(sys.argv)>4 and sys.argv[4]=='wide'
def w(p,t):
    p=os.path.join(W,p); os.makedirs(os.path.dirname(p),exist_ok=True); open(p,'w').write(t)
SZ=[12,40,76,130]
def src(m,i,n,deps):
    # each file imports up to three earlier files of its module, and now and then a file of a module below
    own=sorted(set(random.choice(range(i)) for _ in range(3))) if i else []
    low=[(d,random.randrange(SZ[d%4])) for d in deps if random.random()<(1 if i==0 else .25)]
    s=["import 'package:flutter/material.dart';"]
    s+=[f"import 'package:m{d:02}/f{j}.dart';" for d,j in low]
    s+=[f"import 'f{j}.dart';" for j in own]
    s.append(f"class W{m}x{i} extends StatelessWidget {{\n  const W{m}x{i}({{super.key, this.label = 'w{m}x{i}', this.size = {i}.0}});\n  final String label;\n  final double size;")
    for k in range(8):
        s.append(f"  Widget part{k}(BuildContext context, int count) {{\n    final ThemeData theme = Theme.of(context);\n    final List<Widget> rows = <Widget>[];\n    for (int index = 0; index < count; index++) {{\n      rows.add(Padding(padding: EdgeInsets.all(size + {k}), child: Text('$label {k} $index', style: theme.textTheme.bodyMedium)));\n    }}\n    return Column(mainAxisSize: MainAxisSize.min, children: rows);\n  }}\n")
    s.append("  List<Widget> get below => const <Widget>[" + ", ".join([f"W{m}x{j}()" for j in own]+[f"W{d}x{j}()" for d,j in low]) + "];\n")
    s.append("  @override\n  Widget build(BuildContext context) => SingleChildScrollView(child: Column(children: <Widget>[part0(context, 1), Text(label), Text('${below.length}')]));\n}")
    return '\n'.join(s)+'\n'
for m in range(N):
    n=SZ[m%4]; deps=sorted(random.sample(range(N//3 if m<2*N//3 else 2*N//3),min(8,N//3))) if WIDE and m>=N//3 else [] if WIDE else sorted({d for d in (m-1,m-2,m-5) if d>=0})
    for i in range(n): w(f'modules/m{m:02}/lib/f{i}.dart',src(m,i,n,deps))
    hub='"@deps//:flutter", "@deps//:cupertino_icons", "@deps//:flutter_localized_locales"'
    dl=', '.join(f'"//modules/m{d:02}"' for d in deps)
    b='load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")\n\n'
    b+=f'flutter_library(\n    name = "m{m:02}",\n    package_name = "m{m:02}",\n    srcs = glob(["lib/**/*.dart"]),\n    visibility = ["//visibility:public"],\n    deps = [{dl+", " if dl else ""}{hub}],\n)\n'
    for t,f in enumerate(random.sample(range(n//2,n),3)):
        b+=f'\nflutter_test(\n    name = "t{t}_test",\n    package_name = "m{m:02}",\n    main = "test/t{t}_test.dart",\n    deps = [":m{m:02}", "@deps//:flutter", "@deps//:flutter_test"],\n)\n'
        w(f'modules/m{m:02}/test/t{t}_test.dart',f"import 'package:flutter/material.dart';\nimport 'package:flutter_test/flutter_test.dart';\nimport 'package:m{m:02}/f{f}.dart';\n\nvoid main() {{\n  testWidgets('shows {t}', (WidgetTester tester) async {{\n    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: W{m}x{f}(label: 'top{t}'))));\n    expect(find.text('top{t}'), findsOneWidget);\n  }});\n}}\n")
    w(f'modules/m{m:02}/BUILD.bazel',b)
for f in ('pubspec.yaml','pubspec.lock'): shutil.copy(E+f,os.path.join(W,f))
w('BUILD.bazel','exports_files(["pubspec.yaml", "pubspec.lock"])\n')
w('.bazelversion',open(E+'.bazelversion').read() if os.path.exists(E+'.bazelversion') else '9.4.0\n')
