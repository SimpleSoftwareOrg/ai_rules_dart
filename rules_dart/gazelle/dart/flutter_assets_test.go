package dart

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

func renderRule(t *testing.T, r *rule.Rule) string {
	t.Helper()
	f := rule.EmptyFile("BUILD.bazel", "")
	r.Insert(f)
	return string(f.Format())
}

func TestFlutterAssetsAndApplicationGolden(t *testing.T) {
	root := t.TempDir()
	pkgDir := filepath.Join(root, "my_app")
	writeFile(t, pkgDir, "pubspec.yaml", `name: my_app
dependencies:
  flutter:
    sdk: flutter

flutter:
  uses-material-design: true
  assets:
    - assets/logo.png
    - assets/images/
    - path: assets/pro/
      flavors:
        - pro
      platforms:
        - android
    - flavors:
        - free
      path: assets/free_icon.png
    - {path: assets/flow.png, flavors: [dev]}
    - packages/some_pkg/backgrounds/bg.png
    - assets/missing.png
  fonts:
    - family: AppSans
      fonts:
        - asset: fonts/AppSans-Regular.ttf
        - weight: 700
          asset: fonts/AppSans-Bold.ttf
  shaders:
    - shaders/ripple.frag
  licenses:
    - NOTICE_EXTRA
`)
	writeFile(t, pkgDir, "assets/logo.png", "logo")
	writeFile(t, pkgDir, "assets/2.0x/logo.png", "logo2x")
	writeFile(t, pkgDir, "assets/images/banner.png", "banner")
	writeFile(t, pkgDir, "assets/images/2.0x/banner.png", "banner2x")
	writeFile(t, pkgDir, "assets/images/3.0x/banner.png", "banner3x")
	// Nested non-variant subfolder under assets/images/ must NOT be matched (folder is non-recursive).
	writeFile(t, pkgDir, "assets/images/nested/ignored.png", "nested")
	writeFile(t, pkgDir, "assets/pro/pro.png", "pro")
	writeFile(t, pkgDir, "assets/free_icon.png", "free")
	writeFile(t, pkgDir, "assets/flow.png", "flow")
	writeFile(t, pkgDir, "fonts/AppSans-Regular.ttf", "ttf")
	writeFile(t, pkgDir, "fonts/AppSans-Bold.ttf", "ttf")
	writeFile(t, pkgDir, "shaders/ripple.frag", "frag")
	writeFile(t, pkgDir, "NOTICE_EXTRA", "license")
	writeFile(t, pkgDir, "lib/main.dart", "import 'package:flutter/material.dart';\nvoid main() {}\n")
	writeFile(t, pkgDir, "lib/main_dev.dart", "void main() {}\n")

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}
	d := &dartLang{}

	mainFile := dart("lib/main.dart", []string{"package:flutter/material.dart"})
	mainFile.HasMain = true
	files := []scannedFile{
		mainFile,
		{Path: "lib/main_dev.dart", Dart: true, HasMain: true},
	}
	res := d.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pkgDir,
		Rel:    "my_app",
	}, nil, "my_app", files, map[string]bool{})

	if len(res.Gen) != 2 {
		t.Fatalf("Gen len = %d, want 2 (flutter_library + flutter_application); got %+v", len(res.Gen), res.Gen)
	}
	app := res.Gen[1]
	if app.Kind() != "flutter_application" || app.Name() != "my_app_application" {
		t.Fatalf("app = (%s, %s), want (flutter_application, my_app_application)", app.Kind(), app.Name())
	}

	gotFormatted := renderRule(t, app)
	wantGolden := strings.TrimSpace(`
flutter_application(
    name = "my_app_application",
    package_name = "my_app",
    main = "lib/main.dart",
    pubspec_srcs = glob([
        "NOTICE_EXTRA",
        "assets/2.0x/logo.png",
        "assets/flow.png",
        "assets/free_icon.png",
        "assets/images/*",
        "assets/images/2.0x/*",
        "assets/images/3.0x/*",
        "assets/logo.png",
        "assets/missing.png",
        "assets/pro/*",
        "fonts/AppSans-Bold.ttf",
        "fonts/AppSans-Regular.ttf",
        "shaders/ripple.frag",
    ]),
)
`)
	// Set resolved deps just as Gazelle's Resolve step does, then compare full golden.
	app.SetAttr("deps", []string{":my_app"})
	gotWithDeps := strings.TrimSpace(renderRule(t, app))
	wantWithDeps := strings.Replace(wantGolden, "\n)", "\n    deps = [\":my_app\"],\n)", 1)
	// Also confirm glob never includes recursive "**" or packages/.
	if strings.Contains(gotWithDeps, "**") || strings.Contains(gotWithDeps, "packages/some_pkg") {
		t.Errorf("unexpected recursive ** or packages/ pattern in:\n%s", gotWithDeps)
	}
	if !strings.Contains(gotFormatted, `"assets/images/*"`) || !strings.Contains(gotFormatted, `"assets/missing.png"`) {
		t.Errorf("missing expected patterns in:\n%s", gotFormatted)
	}
	if gotWithDeps != wantWithDeps {
		t.Errorf("golden mismatch:\n--- GOT ---\n%s\n--- WANT ---\n%s", gotWithDeps, wantWithDeps)
	}

	// Verify second run picks up a newly added asset directory in pubspec.yaml.
	oldText, err := os.ReadFile(filepath.Join(pkgDir, "pubspec.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, pkgDir, "pubspec.yaml", strings.Replace(string(oldText), "    - assets/missing.png\n", "    - assets/icons/\n", 1))
	writeFile(t, pkgDir, "assets/icons/star.png", "star")

	existingBuild := buildFile(t, strings.Replace(gotWithDeps, "my_app_application", "custom_app_name", 1)+"\n")
	res2 := d.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pkgDir,
		Rel:    "my_app",
		File:   existingBuild,
	}, nil, "my_app", files, map[string]bool{})
	app2 := res2.Gen[1]
	if app2.Name() != "custom_app_name" {
		t.Errorf("existing flutter_application name = %q, want custom_app_name", app2.Name())
	}
	g, ok := rule.ParseGlobExpr(app2.Attr("pubspec_srcs"))
	if !ok {
		t.Fatalf("pubspec_srcs is not a glob expr")
	}
	hasIcons := false
	for _, p := range g.Patterns {
		if p == "assets/icons/*" {
			hasIcons = true
		}
		if p == "assets/missing.png" {
			t.Errorf("removed entry assets/missing.png still present in %v", g.Patterns)
		}
	}
	if !hasIcons {
		t.Errorf("expected assets/icons/* in updated glob patterns: %v", g.Patterns)
	}
}

func TestFlutterPubspecSrcsDirectiveOff(t *testing.T) {
	root := t.TempDir()
	pkgDir := filepath.Join(root, "app")
	writeFile(t, pkgDir, "pubspec.yaml", "name: app\ndependencies:\n  flutter:\n    sdk: flutter\nflutter:\n  assets:\n    - assets/a.png\n")
	writeFile(t, pkgDir, "assets/a.png", "a")
	writeFile(t, pkgDir, "lib/main.dart", "void main() {}\n")

	c := config.New()
	c.RepoRoot = root
	lang := &dartLang{}
	lang.Configure(c, "", buildFile(t, "# gazelle:dart_flutter_rules on\n# gazelle:flutter_pubspec_srcs off\n"))

	if flutterPubspecSrcsEnabled(c) {
		t.Fatal("flutterPubspecSrcsEnabled = true, want false")
	}

	existing := buildFile(t, `flutter_application(
    name = "app_application",
    main = "lib/main.dart",
    pubspec_srcs = glob(["custom/**"]),
)
`)
	res := lang.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pkgDir,
		Rel:    "app",
		File:   existing,
	}, nil, "app", []scannedFile{{Path: "lib/main.dart", Dart: true, HasMain: true}}, map[string]bool{})

	app := res.Gen[1]
	g, ok := rule.ParseGlobExpr(app.Attr("pubspec_srcs"))
	if !ok || !reflect.DeepEqual(g.Patterns, []string{"custom/**"}) {
		t.Errorf("preserved pubspec_srcs patterns = %v (ok=%v), want [custom/**]", g.Patterns, ok)
	}

	// Fresh package without existing pubspec_srcs emits no pubspec_srcs attr when off.
	resFresh := lang.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pkgDir,
		Rel:    "app",
	}, nil, "app", []scannedFile{{Path: "lib/main.dart", Dart: true, HasMain: true}}, map[string]bool{})
	if resFresh.Gen[1].Attr("pubspec_srcs") != nil {
		t.Errorf("expected nil pubspec_srcs when directive is off, got %v", resFresh.Gen[1].Attr("pubspec_srcs"))
	}
}
