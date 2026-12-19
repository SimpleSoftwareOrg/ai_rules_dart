package dart

import (
	"flag"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
	"github.com/bazelbuild/bazel-gazelle/resolve"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

func TestParsePubspecWorkspaceAndPathDeps(t *testing.T) {
	ws := `
name: monorepo # workspace root
publish_to: none
workspace:
  - apps/mobile # flutter app
  - "packages/*"
`
	if got := parsePubspecWorkspace(ws); !reflect.DeepEqual(got, []string{"apps/mobile", "packages/*"}) {
		t.Errorf("block workspace = %v", got)
	}
	if got := parsePubspecWorkspace("name: r\nworkspace: [a, 'b/c']\n"); !reflect.DeepEqual(got, []string{"a", "b/c"}) {
		t.Errorf("flow workspace = %v", got)
	}

	depsYaml := `
name: app
dependencies:
  flutter:
    sdk: flutter
  core:
    path: ../../packages/core
  outside: {path: '../../extra/outside'}
dev_dependencies:
  test_helper:
    path: ../../packages/test_helper # test only
dependency_overrides:
  override_pkg: {path: ../override_pkg}
`
	wantDeps := map[string]string{
		"core":         "../../packages/core",
		"outside":      "../../extra/outside",
		"test_helper":  "../../packages/test_helper",
		"override_pkg": "../override_pkg",
	}
	if got := parsePubspecPathDeps(depsYaml); !reflect.DeepEqual(got, wantDeps) {
		t.Errorf("parsePubspecPathDeps = %v, want %v", got, wantDeps)
	}
}

func TestParsePubspecNameWithCommentsAndQuotes(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "pubspec.yaml", "name: \"ui_kit\" # flutter ui\ndependencies:\n  name: ignored\n")
	if got := ParsePubspecName(dir); got != "ui_kit" {
		t.Errorf("ParsePubspecName = %q, want ui_kit", got)
	}
}

func TestResolveWorkspaceMembersAndPathDepsWithoutHubFallback(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "MODULE.bazel", `
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps")
`)
	writeFile(t, root, "pubspec.yaml", `
name: monorepo
publish_to: none
workspace:
  - apps/app
  - packages/*
`)
	writeFile(t, root, "apps/app/pubspec.yaml", `
name: app
resolution: workspace
dependencies:
  flutter:
    sdk: flutter
  path_provider: ^2.1.5
  ui_kit: any
  core_shared: any
  outside_pkg:
    path: ../../extra/outside_pkg
  ambig:
    path: ../../vendor/ambig
dev_dependencies:
  flutter_test:
    sdk: flutter
  test_helper:
    path: ../../tools/test_helper
`)
	writeFile(t, root, "packages/ui/pubspec.yaml", "name: ui_kit\nresolution: workspace\ndependencies:\n  flutter:\n    sdk: flutter\n  core_shared: any\n")
	// Two packages with the same folder basename `shared`.
	writeFile(t, root, "packages/shared/pubspec.yaml", "name: core_shared\nresolution: workspace\n")
	writeFile(t, root, "features/shared/pubspec.yaml", "name: feature_shared\n")
	// Package outside `workspace:` list referenced via `path:`.
	writeFile(t, root, "extra/outside_pkg/pubspec.yaml", "name: outside_pkg\n")
	// Two packages with the same package name, disambiguated by `path:`.
	writeFile(t, root, "packages/ambig/pubspec.yaml", "name: ambig\n")
	writeFile(t, root, "vendor/ambig/pubspec.yaml", "name: ambig\n")
	// Dev-only path dependency outside `workspace:`.
	writeFile(t, root, "tools/test_helper/pubspec.yaml", "name: test_helper\n")
	// Workspace member that no app imports.
	writeFile(t, root, "packages/unused/pubspec.yaml", "name: unused\nresolution: workspace\n")

	c := config.New()
	c.RepoRoot = root
	rc := &resolve.Configurer{}
	rc.RegisterFlags(flag.NewFlagSet("test", flag.ContinueOnError), "update", c)
	rc.Configure(c, "", nil)
	c.Exts[flutterRulesDirective] = true
	d := &dartLang{}

	// Leave RuleIndex empty to simulate partial Gazelle run (`gazelle apps/app`)
	// before sibling BUILD files exist; also index only packages/ambig to verify
	// explicit `path: ../../vendor/ambig` wins over an unrelated RuleIndex match.
	ix := resolve.NewRuleIndex(func(*rule.Rule, string) resolve.Resolver { return d })
	pkgAmbigRule := rule.NewRule("dart_library", "ambig")
	pkgAmbigRule.SetAttr("package_name", "ambig")
	ix.AddRule(c, pkgAmbigRule, fileAt(t, filepath.Join(root, "packages/ambig/BUILD.bazel"), "packages/ambig"))
	ix.Finish()

	appRule := rule.NewRule("flutter_library", "app")
	appImports := newImportSet("app")
	appImports.preferFlutterHub = true
	appImports.packages["flutter"] = true
	appImports.packages["path_provider"] = true
	appImports.packages["ui_kit"] = true
	appImports.packages["core_shared"] = true
	appImports.packages["outside_pkg"] = true
	appImports.packages["ambig"] = true
	appImports.packages["test_helper"] = true

	d.Resolve(c, ix, nil, appRule, appImports, label.New("", "apps/app", "app"))
	wantDeps := []string{
		"//extra/outside_pkg",
		"//packages/shared:core_shared",
		"//packages/ui:ui_kit",
		"//tools/test_helper",
		"//vendor/ambig",
		"@deps//:flutter",
		"@deps//:path_provider",
	}
	if got := appRule.AttrStrings("deps"); !reflect.DeepEqual(got, wantDeps) {
		t.Errorf("app deps = %v, want %v", got, wantDeps)
	}

	// Same-basename packages resolve distinctly by their package names.
	featRule := rule.NewRule("flutter_library", "feature_app")
	featImports := newImportSet("feature_app")
	featImports.packages["feature_shared"] = true
	ix2 := resolve.NewRuleIndex(func(*rule.Rule, string) resolve.Resolver { return d })
	fShared := rule.NewRule("flutter_library", "feature_shared")
	fShared.SetAttr("package_name", "feature_shared")
	ix2.AddRule(c, fShared, fileAt(t, filepath.Join(root, "features/shared/BUILD.bazel"), "features/shared"))
	pShared := rule.NewRule("dart_library", "core_shared")
	pShared.SetAttr("package_name", "core_shared")
	ix2.AddRule(c, pShared, fileAt(t, filepath.Join(root, "packages/shared/BUILD.bazel"), "packages/shared"))
	ix2.Finish()

	d.Resolve(c, ix2, nil, featRule, featImports, label.New("", "apps/app", "app"))
	if got := featRule.AttrStrings("deps"); !reflect.DeepEqual(got, []string{"//features/shared:feature_shared"}) {
		t.Errorf("same-basename deps = %v, want [//features/shared:feature_shared]", got)
	}
}

func fileAt(t *testing.T, p, pkg string) *rule.File {
	t.Helper()
	f, err := rule.LoadData(p, pkg, nil)
	if err != nil {
		t.Fatalf("LoadData(%s): %v", p, err)
	}
	return f
}
