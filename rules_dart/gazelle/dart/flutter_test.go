package dart

import (
	"bytes"
	"log"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/resolve"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

func TestFlutterRulesDirective(t *testing.T) {
	lang := NewLanguage()
	found := false
	for _, d := range lang.KnownDirectives() {
		if d == flutterRulesDirective {
			found = true
		}
	}
	if !found {
		t.Fatalf("KnownDirectives() missing %q", flutterRulesDirective)
	}

	for _, tc := range []struct {
		val  string
		want bool
	}{
		{"on", true},
		{"true", true},
		{"", true},
		{"off", false},
		{"false", false},
		{"ON", true},
		{"OFF", false},
	} {
		c := config.New()
		f := buildFile(t, "# gazelle:"+flutterRulesDirective+" "+tc.val+"\n")
		lang.Configure(c, "", f)
		if got := flutterRulesEnabled(c); got != tc.want {
			t.Errorf("value %q: flutterRulesEnabled = %v, want %v", tc.val, got, tc.want)
		}
	}
	if flutterRulesEnabled(config.New()) {
		t.Error("default flutterRulesEnabled = true, want false")
	}
}

func TestApparentLoadsFlutter(t *testing.T) {
	lang := &dartLang{}
	gotDefault := lang.ApparentLoads(func(string) string { return "" })
	wantDefault := map[string][]string{
		"@rules_dart//dart:defs.bzl":          {"dart_library", "dart_binary", "dart_test", "dart_build_runner", "build_runner_sdk_summary", "dart_analysis_options", "dart_analysis_config", "dart_package_metadata"},
		"@rules_flutter//flutter:defs.bzl":    {"flutter_library", "flutter_test", "flutter_application", "flutter_plugin"},
		"@rules_flutter//flutter:linux.bzl":   {"flutter_linux_plugin_library"},
		"@rules_flutter//flutter:windows.bzl": {"flutter_windows_plugin_library"},
		"@rules_flutter//flutter:macos.bzl":   {"flutter_apple_plugin_library"},
	}
	for _, l := range gotDefault {
		want, ok := wantDefault[l.Name]
		if !ok || !reflect.DeepEqual(l.Symbols, want) {
			t.Errorf("default load %+v unexpected", l)
		}
		delete(wantDefault, l.Name)
	}
	if len(wantDefault) != 0 {
		t.Errorf("missing default loads: %v", wantDefault)
	}

	gotCustom := lang.ApparentLoads(func(mod string) string {
		switch mod {
		case "ai_rules_dart":
			return "my_dart"
		case "ai_rules_flutter":
			return "my_flutter"
		}
		return ""
	})
	var names []string
	for _, l := range gotCustom {
		names = append(names, l.Name)
	}
	if want := []string{"@my_dart//dart:defs.bzl", "@my_flutter//flutter:defs.bzl", "@my_flutter//flutter:linux.bzl", "@my_flutter//flutter:windows.bzl", "@my_flutter//flutter:macos.bzl"}; !reflect.DeepEqual(names, want) {
		t.Errorf("apparent loads = %v, want %v", names, want)
	}
}

func TestPubspecHasFlutterDep(t *testing.T) {
	cases := []struct {
		name string
		yaml string
		want bool
	}{
		{
			name: "block mapping",
			yaml: "name: app\ndependencies:\n  flutter:\n    sdk: flutter\n",
			want: true,
		},
		{
			name: "block mapping after other dep",
			yaml: "name: app\ndependencies:\n  path: ^1.9.0\n  # comment\n  flutter:\n    sdk: \"flutter\" # sdk\n",
			want: true,
		},
		{
			name: "flow mapping on flutter",
			yaml: "name: app\ndependencies:\n  'flutter': {sdk: 'flutter'}\n",
			want: true,
		},
		{
			name: "flow mapping on dependencies",
			yaml: "name: app\ndependencies: {flutter: {sdk: flutter}, intl: any}\n",
			want: true,
		},
		{
			name: "pure dart",
			yaml: "name: lib\ndependencies:\n  path: ^1.9.0\n  flutter_lints: ^5.0.0\n",
			want: false,
		},
		{
			name: "dev_dependencies flutter_test only",
			yaml: "name: lib\ndependencies:\n  path: ^1.9.0\ndev_dependencies:\n  flutter_test:\n    sdk: flutter\n",
			want: false,
		},
		{
			name: "top-level flutter section and environment",
			yaml: "name: lib\nenvironment:\n  flutter: \">=3.0.0\"\nflutter:\n  uses-material-design: true\n",
			want: false,
		},
		{
			name: "hosted flutter version",
			yaml: "name: lib\ndependencies:\n  flutter: ^1.0.0\n",
			want: false,
		},
		{
			name: "other package sdk flutter",
			yaml: "name: lib\ndependencies:\n  flutter:\n  other:\n    sdk: flutter\n",
			want: false,
		},
		{
			name: "tab comment after sdk flutter",
			yaml: "name: app\ndependencies:\n  flutter:\n    sdk: \"flutter\"\t# sdk\n",
			want: true,
		},
		{
			name: "nested grandchild sdk flutter ignored",
			yaml: "name: app\ndependencies:\n  flutter:\n    nested:\n      sdk: flutter\n",
			want: false,
		},
		{
			name: "sibling nested map then sdk flutter",
			yaml: "name: app\ndependencies:\n  flutter:\n    nested:\n      a: 1\n    sdk: flutter\n",
			want: true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := pubspecHasFlutterDep(tc.yaml); got != tc.want {
				t.Errorf("got %v, want %v", got, tc.want)
			}
		})
	}
}

func TestL10nGeneratedFiles(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "l10n.yaml", "arb-dir: lib/l10n\ntemplate-arb-file: app_en.arb\noutput-localization-file: app_localizations.dart\n")
	writeFile(t, root, "lib/l10n/app_en.arb", `{"@@locale": "en", "hello": "Hello"}`)
	writeFile(t, root, "lib/l10n/app_pt_BR.arb", `{"hello": "Olá"}`)
	writeFile(t, root, "lib/l10n/custom_zh.arb", `{"@@locale": "zh_Hant", "hello": "你好"}`)

	got := l10nGeneratedFiles(root)
	want := map[string]bool{
		"lib/l10n/app_localizations.dart":    true,
		"lib/l10n/app_localizations_en.dart": true,
		"lib/l10n/app_localizations_pt.dart": true,
		"lib/l10n/app_localizations_zh.dart": true,
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("l10nGeneratedFiles = %v, want %v", got, want)
	}

	// Custom output-dir and untranslated-messages-file
	customRoot := t.TempDir()
	writeFile(t, customRoot, "l10n.yaml", "arb-dir: l10n\noutput-dir: lib/generated\noutput-localization-file: strings.dart\nuntranslated-messages-file: build/untranslated.json\n")
	writeFile(t, customRoot, "l10n/intl_fil.arb", `{"hello": "Kamusta"}`)
	gotCustom := l10nGeneratedFiles(customRoot)
	wantCustom := map[string]bool{
		"lib/generated/strings.dart":     true,
		"lib/generated/strings_fil.dart": true,
		"build/untranslated.json":        true,
	}
	if !reflect.DeepEqual(gotCustom, wantCustom) {
		t.Errorf("custom l10nGeneratedFiles = %v, want %v", gotCustom, wantCustom)
	}
}

func TestGenerateFlutterLibraryWholeAndCodegen(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "MODULE.bazel", `
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps")
`)
	// Flutter package with part file, l10n.yaml, and checked-in l10n output on disk.
	writeFile(t, root, "ui/pubspec.yaml", "name: ui_kit\ndependencies:\n  flutter:\n    sdk: flutter\n")
	writeFile(t, root, "ui/l10n.yaml", "arb-dir: lib/l10n\n")
	writeFile(t, root, "ui/lib/l10n/app_en.arb", `{"@@locale": "en"}`)
	writeFile(t, root, "ui/lib/l10n/app_localizations.dart", "import 'package:intl/intl.dart';\n")
	writeFile(t, root, "ui/lib/l10n/app_localizations_en.dart", "part of 'app_localizations.dart';\n")
	writeFile(t, root, "ui/lib/l10n/helper.dart", "String l10nHelper() => 'ok';\n")
	writeFile(t, root, "ui/lib/ui.dart", "import 'package:flutter/material.dart';\nimport 'package:flutter_localizations/flutter_localizations.dart';\npart 'ui_part.dart';\n")
	writeFile(t, root, "ui/lib/ui_part.dart", "part of 'ui.dart';\n")

	// Flutter package WITHOUT package:flutter import (only dart:ui).
	writeFile(t, root, "canvas/pubspec.yaml", "name: canvas_pkg\ndependencies: {flutter: {sdk: flutter}}\n")
	writeFile(t, root, "canvas/lib/canvas.dart", "import 'dart:ui';\nimport 'package:ui_kit/ui.dart';\n")

	// Pure Dart package in the same workspace.
	writeFile(t, root, "core/pubspec.yaml", "name: core\ndependencies:\n  path: ^1.9.0\n")
	writeFile(t, root, "core/lib/core.dart", "import 'package:path/path.dart';\n")

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}
	d := &dartLang{}

	// Note: generateWholePackage uses walk.GetDirInfo in real Gazelle; call codegenRules directly
	// with scanned files to unit-test both whole-package (cg == nil) and codegen (cg != nil).
	uiFiles := []scannedFile{
		dart("lib/l10n/app_localizations.dart", []string{"package:intl/intl.dart"}),
		{Path: "lib/l10n/app_localizations_en.dart", Dart: true, PartOf: "app_localizations.dart"},
		dart("lib/l10n/helper.dart", nil),
		dart("lib/ui.dart", []string{"package:flutter/material.dart", "package:flutter_localizations/flutter_localizations.dart"}, "ui_part.dart"),
		{Path: "lib/ui_part.dart", Dart: true, PartOf: "ui.dart"},
	}

	uiRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "ui"),
		Rel:    "ui",
		File:   buildFile(t, "dart_library(name = \"ui_kit\", package_name = \"ui_kit\", srcs = [\"lib/ui.dart\"])\n"),
	}, nil, "ui_kit", uiFiles, map[string]bool{})

	if len(uiRes.Gen) != 1 || uiRes.Gen[0].Kind() != "flutter_library" || uiRes.Gen[0].Name() != "ui_kit" {
		t.Fatalf("ui Gen = %+v, want single flutter_library ui_kit", uiRes.Gen)
	}
	wantSrcs := []string{"lib/l10n/helper.dart", "lib/ui.dart", "lib/ui_part.dart"}
	if got := uiRes.Gen[0].AttrStrings("srcs"); !reflect.DeepEqual(got, wantSrcs) {
		t.Errorf("ui srcs = %v, want %v", got, wantSrcs)
	}
	if len(uiRes.Empty) != 1 || uiRes.Empty[0].Kind() != "dart_library" || uiRes.Empty[0].Name() != "ui_kit" {
		t.Errorf("ui Empty = %+v, want dart_library ui_kit for transition", uiRes.Empty)
	}
	uiImports := uiRes.Imports[0].(*importSet)
	if uiImports.packages["intl"] {
		t.Errorf("excluded l10n file leaked intl into uiImports: %v", uiImports.SortedPackages())
	}

	// Codegen writer (cg != nil): flutter_library + dart_build_runner + flutter_sdk_summary, even without package:flutter import.
	cg := &codegen{
		hub:        "build_deps",
		extensions: []buildExtension{mustExt(t, ".dart", ".g.dart")},
	}
	canvasFiles := []scannedFile{
		dart("lib/canvas.dart", []string{"dart:ui", "package:ui_kit/ui.dart"}, "canvas.g.dart"),
		dart("lib/l10n/app_localizations.dart", nil),
	}
	// Add l10n.yaml in canvas/ to ensure codegen also excludes l10n outputs.
	writeFile(t, root, "canvas/l10n.yaml", "arb-dir: lib/l10n\n")
	canvasRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "canvas"),
		Rel:    "canvas",
	}, cg, "canvas_pkg", canvasFiles, map[string]bool{})
	if len(canvasRes.Gen) != 3 {
		t.Fatalf("canvas Gen count = %d, want 3 (flutter_library, dart_build_runner, build_runner_sdk_summary)", len(canvasRes.Gen))
	}
	if canvasRes.Gen[0].Kind() != "flutter_library" {
		t.Errorf("canvas Gen[0].Kind = %q, want flutter_library", canvasRes.Gen[0].Kind())
	}
	if got := canvasRes.Gen[0].AttrStrings("srcs"); !reflect.DeepEqual(got, []string{":lib/canvas.g.dart", "lib/canvas.dart"}) {
		t.Errorf("canvas srcs = %v", got)
	}
	if canvasRes.Gen[1].Kind() != "dart_build_runner" || canvasRes.Gen[1].AttrString("sdk_summary") != ":flutter_sdk_summary" {
		t.Errorf("canvas Gen[1] = %s sdk_summary=%q", canvasRes.Gen[1].Kind(), canvasRes.Gen[1].AttrString("sdk_summary"))
	}
	if canvasRes.Gen[2].Kind() != "build_runner_sdk_summary" {
		t.Errorf("canvas Gen[2].Kind = %q, want build_runner_sdk_summary", canvasRes.Gen[2].Kind())
	}

	// Pure Dart package in the same workspace still gets dart_library.
	coreRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "core"),
		Rel:    "core",
	}, nil, "core", []scannedFile{dart("lib/core.dart", []string{"package:path/path.dart"})}, map[string]bool{})
	if len(coreRes.Gen) != 1 || coreRes.Gen[0].Kind() != "dart_library" {
		t.Errorf("core Gen = %+v, want dart_library", coreRes.Gen)
	}

	// Verify Imports indexing for flutter_library and Resolve (intra-repo + flutter.pub hub).
	specs := d.Imports(c, uiRes.Gen[0], nil)
	wantSpecs := []resolve.ImportSpec{{Lang: dartName, Imp: "ui_kit"}}
	if !reflect.DeepEqual(specs, wantSpecs) {
		t.Errorf("Imports(flutter_library) = %+v, want %+v", specs, wantSpecs)
	}
	// Different rule name vs package_name
	renamed := rule.NewRule("flutter_library", "lib")
	renamed.SetAttr("package_name", "ui_kit")
	wantRenamed := []resolve.ImportSpec{{Lang: dartName, Imp: "lib"}, {Lang: dartName, Imp: "ui_kit"}}
	if got := d.Imports(c, renamed, nil); !reflect.DeepEqual(got, wantRenamed) {
		t.Errorf("Imports(renamed flutter_library) = %+v, want %+v", got, wantRenamed)
	}

	// Verify pubLabelFor prefers flutter.pub hub when MODULE.bazel has both pub.from_lock and flutter.pub.
	multiRoot := t.TempDir()
	writeFile(t, multiRoot, "MODULE.bazel", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "build_deps", lock = "//:pubspec.lock")
use_repo(pub, "build_deps")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps")
`)
	dm := &dartLang{}
	cm := &config.Config{RepoRoot: multiRoot, Exts: map[string]interface{}{}}
	flImports := &importSet{preferFlutterHub: true}
	for _, pkg := range []string{"flutter", "flutter_localizations", "flutter_web_plugins", "go_router"} {
		if got := dm.pubLabelFor(cm, flImports, pkg); got != label.New("deps", "", pkg) {
			t.Errorf("pubLabelFor(%q) = %s, want @deps//:%s", pkg, got, pkg)
		}
	}
	// Configured # gazelle:dart_pub_deps_repo wins.
	cmOverride := &config.Config{RepoRoot: multiRoot, Exts: map[string]interface{}{pubDepsRepoDirective: "custom_deps"}}
	if got := dm.pubLabelFor(cmOverride, flImports, "flutter"); got != label.New("custom_deps", "", "flutter") {
		t.Errorf("configured pubLabelFor(flutter) = %s, want @custom_deps//:flutter", got)
	}
	// Silence unused os import check if any
	_ = os.Stdout
}

func TestTestKindDirective(t *testing.T) {
	lang := NewLanguage()
	found := false
	for _, d := range lang.KnownDirectives() {
		if d == testKindDirective {
			found = true
		}
	}
	if !found {
		t.Fatalf("KnownDirectives() missing %q", testKindDirective)
	}

	for _, tc := range []struct {
		val        string
		flutterPkg bool
		want       string
	}{
		{"", true, "flutter_test"},
		{"", false, "dart_test"},
		{"dart_test", true, "dart_test"},
		{"flutter_test", true, "flutter_test"},
		{"flutter_test", false, "flutter_test"},
		{" dart_test ", true, "dart_test"},
	} {
		d := &dartLang{}
		c := config.New()
		f := buildFile(t, "# gazelle:"+testKindDirective+" "+tc.val+"\n")
		d.Configure(c, "pkg", f)
		if len(d.fatal) != 0 {
			t.Fatalf("value %q unexpected fatal: %v", tc.val, d.fatal)
		}
		if got := testKindOf(c, tc.flutterPkg); got != tc.want {
			t.Errorf("val=%q flutterPkg=%v: got %q, want %q", tc.val, tc.flutterPkg, got, tc.want)
		}
	}

	d := &dartLang{}
	c := config.New()
	d.Configure(c, "pkg", buildFile(t, "# gazelle:"+testKindDirective+" bogus_test\n"))
	if len(d.fatal) != 1 || !strings.Contains(d.fatal[0], testKindDirective) {
		t.Errorf("invalid test kind fatal = %v, want single error naming %s", d.fatal, testKindDirective)
	}
}

func TestGenerateFlutterTestsAndTransitions(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "ui/pubspec.yaml", "name: ui_kit\ndependencies:\n  flutter:\n    sdk: flutter\n")
	writeFile(t, root, "pure/pubspec.yaml", "name: pure\ndependencies:\n  path: ^1.9.0\n")

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}

	uiFiles := []scannedFile{
		dart("lib/ui.dart", []string{"package:flutter/widgets.dart"}),
		dart("test/helpers/common.dart", []string{"package:flutter_test/flutter_test.dart"}),
		dart("test/a/x_test.dart", []string{"package:flutter_test/flutter_test.dart", "package:ui_kit/ui.dart", "../helpers/common.dart"}),
		// Pure package:test import without package:flutter_test — still gets flutter_test.
		dart("test/b/x_test.dart", []string{"package:test/test.dart", "package:ui_kit/ui.dart", "../helpers/common.dart"}),
	}
	res := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "ui"),
		Rel:    "ui",
		File: buildFile(t, `
dart_test(name = "a/x_test", main = "test/a/x_test.dart")
`),
	}, nil, "ui_kit", uiFiles, map[string]bool{})

	byName := map[string]*rule.Rule{}
	for _, r := range res.Gen {
		byName[r.Name()] = r
	}
	for _, name := range []string{"a/x_test", "b/x_test"} {
		r := byName[name]
		if r == nil {
			t.Fatalf("missing test rule %q in %+v", name, res.Gen)
		}
		if r.Kind() != "flutter_test" {
			t.Errorf("%s kind = %q, want flutter_test", name, r.Kind())
		}
		if r.AttrString("package_name") != "ui_kit" {
			t.Errorf("%s package_name = %q, want ui_kit", name, r.AttrString("package_name"))
		}
		if r.Attr("data") != nil {
			t.Errorf("%s unexpectedly emitted data = %v", name, r.Attr("data"))
		}
		if want := []string{"test/helpers/common.dart"}; !reflect.DeepEqual(r.AttrStrings("srcs"), want) {
			t.Errorf("%s srcs = %v, want %v", name, r.AttrStrings("srcs"), want)
		}
	}
	if len(res.Empty) != 1 || res.Empty[0].Kind() != "dart_test" || res.Empty[0].Name() != "a/x_test" {
		t.Errorf("Empty = %+v, want dart_test a/x_test", res.Empty)
	}

	// Codegen writer emits flutter_test with generated mocks in srcs.
	cg := &codegen{
		hub:        "deps",
		extensions: []buildExtension{mustExt(t, ".dart", ".mocks.dart")},
	}
	cgFiles := []scannedFile{
		dart("lib/ui.dart", []string{"package:flutter/widgets.dart"}),
		dart("test/c_test.dart", []string{"package:flutter_test/flutter_test.dart", "c_test.mocks.dart"}),
	}
	cgRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "ui"),
		Rel:    "ui",
	}, cg, "ui_kit", cgFiles, map[string]bool{})
	var foundC *rule.Rule
	for _, r := range cgRes.Gen {
		if r.Name() == "c_test" {
			foundC = r
		}
	}
	if foundC == nil || foundC.Kind() != "flutter_test" {
		t.Fatalf("codegen c_test = %+v, want flutter_test", foundC)
	}
	if got := foundC.AttrStrings("srcs"); !reflect.DeepEqual(got, []string{":test/c_test.mocks.dart"}) {
		t.Errorf("codegen c_test srcs = %v", got)
	}

	// # gazelle:dart_test_kind dart_test overrides flutter_test -> dart_test and transitions cleanly.
	cDartTest := config.New()
	cDartTest.RepoRoot = root
	cDartTest.Exts = map[string]interface{}{flutterRulesDirective: true, testKindDirective: "dart_test"}
	overrideRes := codegenRules(language.GenerateArgs{
		Config: cDartTest,
		Dir:    filepath.Join(root, "ui"),
		Rel:    "ui",
		File:   buildFile(t, `flutter_test(name = "a/x_test", package_name = "ui_kit", main = "test/a/x_test.dart")`),
	}, nil, "ui_kit", uiFiles, map[string]bool{})
	for _, r := range overrideRes.Gen {
		if r.Name() == "a/x_test" || r.Name() == "b/x_test" {
			if r.Kind() != "dart_test" {
				t.Errorf("override %s kind = %q, want dart_test", r.Name(), r.Kind())
			}
			if r.Attr("package_name") != nil {
				t.Errorf("override %s dart_test unexpectedly set package_name", r.Name())
			}
		}
	}
	if len(overrideRes.Empty) != 1 || overrideRes.Empty[0].Kind() != "flutter_test" || overrideRes.Empty[0].Name() != "a/x_test" {
		t.Errorf("override Empty = %+v, want flutter_test a/x_test", overrideRes.Empty)
	}

	// # keep on old dart_library or dart_test / flutter_test skips Empty and skips emitting conflicting rule.
	keptRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "ui"),
		Rel:    "ui",
		File: buildFile(t, `
# keep
dart_library(name = "ui_kit", package_name = "ui_kit", srcs = ["lib/ui.dart"])
# keep
dart_test(name = "a/x_test", main = "test/a/x_test.dart")
`),
	}, nil, "ui_kit", uiFiles, map[string]bool{})
	if len(keptRes.Empty) != 0 {
		t.Errorf("keptRes.Empty = %+v, want empty when # keep is set", keptRes.Empty)
	}
	for _, r := range keptRes.Gen {
		if r.Name() == "ui_kit" || r.Name() == "a/x_test" {
			t.Errorf("keptRes.Gen emitted %s despite # keep on old rule", r.Name())
		}
	}
	if len(keptRes.Gen) != len(keptRes.Imports) {
		t.Errorf("Gen/Imports length mismatch: %d vs %d", len(keptRes.Gen), len(keptRes.Imports))
	}

	// Pure Dart package still emits dart_test.
	pureRes := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "pure"),
		Rel:    "pure",
	}, nil, "pure", []scannedFile{dart("test/p_test.dart", nil)}, map[string]bool{})
	if len(pureRes.Gen) != 1 || pureRes.Gen[0].Kind() != "dart_test" {
		t.Errorf("pure test Gen = %+v, want dart_test", pureRes.Gen)
	}
}

func TestIntegrationTestNotice(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "app/pubspec.yaml", "name: app\ndependencies:\n  flutter:\n    sdk: flutter\n")
	writeFile(t, root, "app/lib/main.dart", "void main() {}\n")
	writeFile(t, root, "app/integration_test/a_test.dart", "void main() {}\n")
	writeFile(t, root, "app/integration_test/b_test.dart", "void main() {}\n")

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}

	var buf bytes.Buffer
	origOut := log.Writer()
	origFlags := log.Flags()
	log.SetOutput(&buf)
	log.SetFlags(0)
	defer func() {
		log.SetOutput(origOut)
		log.SetFlags(origFlags)
	}()

	res := codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "app"),
		Rel:    "app",
	}, nil, "app", []scannedFile{dart("lib/main.dart", nil)}, map[string]bool{})
	for _, r := range res.Gen {
		if strings.Contains(r.Name(), "a_test") || strings.Contains(r.Name(), "b_test") {
			t.Errorf("unexpectedly generated rule for integration_test: %s", r.Name())
		}
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 1 || !strings.Contains(lines[0], "flutter_integration_test") {
		t.Errorf("integration_test log = %q, want 1 line naming flutter_integration_test", buf.String())
	}

	// Suppress notice when flutter_integration_test is already declared.
	buf.Reset()
	codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    filepath.Join(root, "app"),
		Rel:    "app",
		File:   buildFile(t, `flutter_integration_test(name = "app_test", srcs = ["integration_test/a_test.dart"])`),
	}, nil, "app", []scannedFile{dart("lib/main.dart", nil)}, map[string]bool{})
	if buf.Len() != 0 {
		t.Errorf("unexpected log when flutter_integration_test exists: %q", buf.String())
	}

	// Per-directory mode on integration_test/ skips dart_test and logs once.
	buf.Reset()
	dirRes := generateDirectoryRules(language.GenerateArgs{
		Config:       c,
		Dir:          filepath.Join(root, "app", "integration_test"),
		Rel:          "app/integration_test",
		RegularFiles: []string{"a_test.dart", "b_test.dart"},
	})
	if len(dirRes.Gen) != 0 {
		t.Errorf("generateDirectoryRules(integration_test) generated %+v, want none", dirRes.Gen)
	}
	dirLines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(dirLines) != 1 || !strings.Contains(dirLines[0], "flutter_integration_test") {
		t.Errorf("generateDirectoryRules log = %q, want 1 line naming flutter_integration_test", buf.String())
	}

	// Pure-Dart package with integration_test/ under `# gazelle:dart_flutter_rules on`
	// skips integration_test/ without logging a Flutter notice.
	writeFile(t, root, "pure/pubspec.yaml", "name: pure\ndependencies:\n  path: ^1.9.0\n")
	writeFile(t, root, "pure/integration_test/a_test.dart", "void main() {}\n")
	buf.Reset()
	pureDirRes := generateDirectoryRules(language.GenerateArgs{
		Config:       c,
		Dir:          filepath.Join(root, "pure", "integration_test"),
		Rel:          "pure/integration_test",
		RegularFiles: []string{"a_test.dart"},
	})
	if len(pureDirRes.Gen) != 0 {
		t.Errorf("generateDirectoryRules(pure/integration_test) generated %+v, want none", pureDirRes.Gen)
	}
	if buf.Len() != 0 {
		t.Errorf("unexpected log for pure-Dart integration_test: %q", buf.String())
	}
}
