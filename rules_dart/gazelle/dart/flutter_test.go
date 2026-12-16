package dart

import (
	"os"
	"path/filepath"
	"reflect"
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
		"@rules_dart//dart:defs.bzl":       {"dart_library", "dart_binary", "dart_test", "dart_build_runner", "build_runner_sdk_summary", "dart_analysis_options", "dart_analysis_config", "dart_package_metadata"},
		"@rules_flutter//flutter:defs.bzl": {"flutter_library"},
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
	if want := []string{"@my_dart//dart:defs.bzl", "@my_flutter//flutter:defs.bzl"}; !reflect.DeepEqual(names, want) {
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
