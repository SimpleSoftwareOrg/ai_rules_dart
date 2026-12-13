package dart

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

func sf(p string, imports []string, parts []string, partOf string) scannedFile {
	f := scannedFile{Path: p, Dart: true, Parts: parts, PartOf: partOf}
	for _, u := range imports {
		f.Imports = append(f.Imports, classifyURI(u))
	}
	return f
}

func TestRefPath(t *testing.T) {
	for _, c := range []struct{ from, uri, want string }{
		{"lib/src/a.dart", "b.dart", "lib/src/b.dart"},
		{"lib/src/a.dart", "../c.dart", "lib/c.dart"},
		{"lib/src/a.dart", "package:app/x/y.dart", "lib/x/y.dart"},
		{"lib/src/a.dart", "package:other/x.dart", ""},
		{"lib/src/a.dart", "dart:io", ""},
	} {
		if got := refPath(c.from, c.uri, "app"); got != c.want {
			t.Errorf("refPath(%q, %q) = %q, want %q", c.from, c.uri, got, c.want)
		}
	}
}

func TestSplitPackagePartsTravelWithTheirLibrary(t *testing.T) {
	p := newSplitPackage("app", []scannedFile{
		sf("lib/a.dart", []string{"b.dart"}, []string{"a.g.dart"}, ""),
		sf("lib/a.g.dart", nil, nil, "a.dart"),
		sf("lib/b.dart", []string{"dart:io"}, nil, ""),
		sf("lib/c.dart", []string{"a.g.dart"}, nil, ""), // names the part: an edge to its library
		// The owner does not list this one, but it says `part of`.
		sf("lib/d_part.dart", nil, nil, "d.dart"),
		sf("lib/d.dart", nil, nil, ""),
	})
	if want := []string{"lib/a.dart", "lib/b.dart", "lib/c.dart", "lib/d.dart"}; !reflect.DeepEqual(p.libs, want) {
		t.Fatalf("libraries %v, want %v", p.libs, want)
	}
	if want := []string{"lib/a.dart", "lib/a.g.dart"}; !reflect.DeepEqual(p.members[0], want) {
		t.Errorf("members of a: %v", p.members[0])
	}
	if p.units[0].Files != 2 {
		t.Errorf("a has %d files", p.units[0].Files)
	}
	if !reflect.DeepEqual(p.units[0].Deps, []int{1}) {
		t.Errorf("a deps %v", p.units[0].Deps)
	}
	if !reflect.DeepEqual(p.units[2].Deps, []int{0}) {
		t.Errorf("c deps %v", p.units[2].Deps)
	}
	if !reflect.DeepEqual(p.members[3], []string{"lib/d.dart", "lib/d_part.dart"}) {
		t.Errorf("members of d: %v", p.members[3])
	}
}

// A ring of `part` directives is not valid Dart, but Gazelle runs on packages that
// somebody is editing: each file of the ring is a library of its own, with or
// without another library next to them.
func TestSplitPackagePartRing(t *testing.T) {
	ring := []scannedFile{
		sf("lib/a.dart", nil, []string{"b.dart"}, ""),
		sf("lib/b.dart", nil, []string{"c.dart"}, ""),
		sf("lib/c.dart", nil, []string{"a.dart"}, ""),
	}
	want := []string{"lib/a.dart", "lib/b.dart", "lib/c.dart"}
	if p := newSplitPackage("app", ring); !reflect.DeepEqual(p.libs, want) {
		t.Errorf("libraries %v, want %v", p.libs, want)
	}
	// With a part that hangs off the ring, and a library that has nothing to do with it.
	p := newSplitPackage("app", append(ring, sf("lib/c_part.dart", nil, nil, "c.dart"), sf("lib/z.dart", nil, nil, "")))
	if want := append(want, "lib/z.dart"); !reflect.DeepEqual(p.libs, want) {
		t.Errorf("libraries %v, want %v", p.libs, want)
	}
	if want := [][]string{{"lib/a.dart"}, {"lib/b.dart"}, {"lib/c.dart", "lib/c_part.dart"}, {"lib/z.dart"}}; !reflect.DeepEqual(p.members, want) {
		t.Errorf("members %v, want %v", p.members, want)
	}
}

// Parts may have parts; the chain has no length limit.
func TestSplitPackageLongPartChain(t *testing.T) {
	var files []scannedFile
	for c := 'a'; c < 'p'; c++ {
		files = append(files, sf("lib/"+string(c)+".dart", nil, []string{string(c+1) + ".dart"}, ""))
	}
	files = append(files, sf("lib/p.dart", nil, nil, "o.dart"))
	p := newSplitPackage("app", files)
	if !reflect.DeepEqual(p.libs, []string{"lib/a.dart"}) || len(p.members[0]) != len(files) {
		t.Errorf("libraries %v, members %v", p.libs, p.members)
	}
}

func TestSplitPackageConditionalAlternatesAreEdges(t *testing.T) {
	p := newSplitPackage("app", []scannedFile{
		sf("lib/client.dart", []string{"stub.dart", "io_impl.dart", "web_impl.dart"}, nil, ""),
		sf("lib/stub.dart", nil, nil, ""),
		sf("lib/io_impl.dart", nil, nil, ""),
		sf("lib/web_impl.dart", nil, nil, ""),
	})
	if len(p.units[0].Deps) != 3 {
		t.Fatalf("client deps %v", p.units[0].Deps)
	}
}

func TestParseDirectivesReadsPartOfAndAlternates(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "a.dart")
	src := "part of 'lib.dart';\nimport 'a.dart'\n    if (dart.library.io) 'b.dart'\n    if (dart.library.html) 'c.dart';\nexport 'd.dart';\npart 'e.dart';\n"
	if err := os.WriteFile(file, []byte(src), 0o644); err != nil {
		t.Fatal(err)
	}
	d, err := parseDartDirectives(file)
	if err != nil {
		t.Fatal(err)
	}
	if d.PartOf != "lib.dart" || len(d.Imports) != 4 || !reflect.DeepEqual(d.Parts, []string{"e.dart"}) {
		t.Errorf("%+v", d)
	}
}

func TestSplitLimitDirective(t *testing.T) {
	for in, want := range map[string]int{"2000": 2000, " 50 ": 50, "off": 0, "0": 0} {
		if got := parseSplitLimit(in, ""); got != want {
			t.Errorf("parseSplitLimit(%q) = %d, want %d", in, got, want)
		}
	}
}

func TestPubspecLanguageVersion(t *testing.T) {
	for in, want := range map[string]string{
		"name: a\nenvironment:\n  sdk: ^3.13.0\n":            "3.13",
		"name: a\nenvironment:\n  sdk: \">=3.4.0 <4.0.0\"\n": "3.4",
		"name: a\nenvironment:\n  flutter: any\n":            "",
		"name: a\nsdk: 1.2\n":                                "",
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "pubspec.yaml"), []byte(in), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := pubspecLanguageVersion(dir); got != want {
			t.Errorf("%q: got %q, want %q", in, got, want)
		}
	}
}

func TestModuleSlug(t *testing.T) {
	p := &splitPackage{}
	for want, files := range map[string][]string{
		"models_user": {"lib/src/models/user/a.dart", "lib/src/models/user/b.dart", "lib/src/x.dart"},
		"a":           {"lib/b.dart", "lib/a.dart"},
		"api":         {"lib/src/api/a.dart"},
	} {
		if got := p.moduleSlug(files); got != want {
			t.Errorf("slug %v = %q, want %q", files, got, want)
		}
	}
}

func TestModuleSpecsFollowTheModulesSources(t *testing.T) {
	f := rule.EmptyFile("BUILD.bazel", "")
	meta := rule.NewRule("dart_package_metadata", "core_package")
	meta.SetAttr("package_name", "core")
	meta.Insert(f)
	m := rule.NewRule("dart_library", "core_a")
	m.SetAttr("srcs", []string{"lib/a.dart", "lib/src/b.dart"})
	m.SetAttr("package", ":core_package")
	m.SetAttr("tags", []string{splitTag})
	m.Insert(f)
	var got []string
	for _, s := range moduleSpecs(nil, m, f) {
		got = append(got, s.Imp)
	}
	if want := []string{"core/a.dart", "core/src/b.dart"}; !reflect.DeepEqual(got, want) {
		t.Errorf("specs %v, want %v", got, want)
	}
	m.SetAttr("tags", []string{"other"})
	if len(moduleSpecs(nil, m, f)) != 0 {
		t.Error("a library that is not a split module has no module specs")
	}
}

func buildFile(t *testing.T, content string) *rule.File {
	t.Helper()
	f, err := rule.LoadData("BUILD.bazel", "", []byte(content))
	if err != nil {
		t.Fatal(err)
	}
	return f
}

func TestMetadataOfAPersonIsNotWritten(t *testing.T) {
	const tagged = `dart_package_metadata(name = "meta", package_name = "app", tags = ["dart_split_module"])
`
	for name, c := range map[string]struct {
		pubspec, build string
		label, version string // version "none": nothing to write
	}{
		"hand-written, pubspec with an sdk": {"name: app\nenvironment:\n  sdk: ^3.4.0\n",
			`dart_package_metadata(name = "app_package", package_name = "app", language_version = "3.9")`, ":app_package", "none"},
		"hand-written, pubspec without an sdk": {"name: app\n",
			`dart_package_metadata(name = "app_package", package_name = "app", language_version = "3.9")`, ":app_package", "none"},
		"hand-written next to the split's": {"name: app\nenvironment:\n  sdk: ^3.4.0\n",
			tagged + `dart_package_metadata(name = "mine", package_name = "app")`, ":mine", "none"},
		"hand-written for two packages": {"name: app\n",
			`dart_package_metadata(name = "x", package_name = "x")
dart_package_metadata(name = "y", package_name = "app")`, ":y", "none"},
		"hand-written for another package": {"name: app\nenvironment:\n  sdk: ^3.4.0\n",
			`dart_package_metadata(name = "other", package_name = "other", language_version = "3.9")`, ":app_package", "3.4"},
		"the split's next to one for another package": {"name: app\nenvironment:\n  sdk: ^3.4.0\n",
			tagged + `dart_package_metadata(name = "other", package_name = "other")`, ":meta", "3.4"},
		"the split's": {"name: app\nenvironment:\n  sdk: ^3.4.0\n", tagged, ":meta", "3.4"},
		"none":        {"name: app\nenvironment:\n  sdk: ^3.4.0\n", "", ":app_package", "3.4"},
		"the name is taken": {"name: app\nenvironment:\n  sdk: ^3.4.0\n",
			`filegroup(name = "app_package")`, ":app_package_2", "3.4"},
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "pubspec.yaml"), []byte(c.pubspec), 0o644); err != nil {
			t.Fatal(err)
		}
		p := &splitPackage{pkg: "app"}
		label, r := p.metadata(language.GenerateArgs{Dir: dir, File: buildFile(t, c.build)})
		version := "none"
		if r != nil {
			version = r.AttrString("language_version")
		}
		if label != c.label || version != c.version {
			t.Errorf("%s: got %s, %s; want %s, %s", name, label, version, c.label, c.version)
		}
	}
}

func TestSplitOwns(t *testing.T) {
	f := buildFile(t, `
dart_library(name = "module", srcs = ["lib/a.dart"], package = ":m", tags = ["dart_split_module"])

# keep
dart_library(name = "kept", srcs = ["lib/a.dart"], package = ":m", tags = ["dart_split_module"])

dart_library(name = "hand", srcs = ["lib/a.dart"], package = ":m", tags = ["manual"])

dart_library(
    name = "edited",
    srcs = [
        "lib/a.dart",
        "gen.dart",  # keep
    ],
    data = ["x"],
    tags = [
        "dart_split_module",
        "manual",
    ],
    visibility = ["//visibility:private"],
)
`)
	for name, want := range map[string]bool{"module": true, "kept": false, "hand": false, "edited": true} {
		if got := splitOwns(ruleNamed(f, name)); got != want {
			t.Errorf("splitOwns(%s) = %v", name, got)
		}
	}
	if got := handEdits(nil, ruleNamed(f, "module")); got != nil {
		t.Errorf("edits of module: %v", got)
	}
	if got, want := handEdits(nil, ruleNamed(f, "edited")), []string{"data", "srcs", "tags", "visibility"}; !reflect.DeepEqual(got, want) {
		t.Errorf("edits of edited: %v, want %v", got, want)
	}
}

func TestUmbrellaBlocked(t *testing.T) {
	for build, want := range map[string]bool{
		``:                           false,
		`dart_library(name = "app")`: false,
		`dart_library(name = "app", srcs = ["lib/a.dart"])`:                                   false,
		`dart_library(name = "app", srcs = glob(["lib/**/*.dart"]))`:                          true,
		`dart_library(name = "app", srcs = ["a"] + glob(["b"]))`:                              true,
		"# keep\ndart_library(name = \"app\", srcs = [\"lib/a.dart\"])":                       true,
		"dart_library(\n    name = \"app\",\n    # keep\n    srcs = [\"lib/a.dart\"],\n)":     true,
		"dart_library(\n    name = \"app\",\n    srcs = [\"lib/a.dart\"],  # keep\n)":         true,
		"dart_library(\n    name = \"app\",\n    srcs = [\n        \"a\",  # keep\n    ],\n)": true,
		`filegroup(name = "app", srcs = glob(["lib/**"]))`:                                    false,
	} {
		if got := umbrellaBlocked(nil, buildFile(t, build), "app"); got != want {
			t.Errorf("umbrellaBlocked(%s) = %v", build, got)
		}
	}
}

func TestHasKind(t *testing.T) {
	c := config.New()
	c.KindMap = map[string]config.MappedKind{
		"dart_library": {FromKind: "dart_library", KindName: "my_library"},
		"dart_binary":  {FromKind: "dart_binary", KindName: "first"},
		"first":        {FromKind: "first", KindName: "second"},
		"dart_test":    {FromKind: "dart_test", KindName: "dart_test"},
	}
	c.AliasMap = map[string]string{"big_library": "my_library", "meta": "dart_package_metadata"}
	for _, k := range []struct {
		have, kind string
		want       bool
	}{
		{"dart_library", "dart_library", true}, // Gazelle maps it in this run
		{"my_library", "dart_library", true},
		{"big_library", "dart_library", true},
		{"second", "dart_binary", true},
		{"dart_test", "dart_test", true},
		{"meta", "dart_package_metadata", true},
		{"my_library", "dart_binary", false},
		{"other", "dart_library", false},
	} {
		if got := hasKind(c, rule.NewRule(k.have, "x"), k.kind); got != k.want {
			t.Errorf("hasKind(%s, %s) = %v", k.have, k.kind, got)
		}
	}
}

func TestLocalRefs(t *testing.T) {
	f := buildFile(t, `x(
    name = "x",
    args = ["plain"],
    data = select({"//c:d": [":in_select"], "//conditions:default": ["bare"]}),
    main = "bin/main.dart",
    other = ["//a/pkg:full", "@//a/pkg:at", "//a/pkg", "//b:no", "@repo//:no", ":colon"],
    package_name = "app",
    srcs = glob(["lib/**"]),
    tags = [":no"],
)`)
	got := sortedKeys(localRefs(language.GenerateArgs{Rel: "a/pkg", File: f}, f.Rules[0]))
	want := []string{"at", "bare", "bin/main.dart", "colon", "full", "in_select", "lib/**", "pkg"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %v, want %v", got, want)
	}
}
