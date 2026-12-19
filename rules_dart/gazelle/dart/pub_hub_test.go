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
)

func TestModuleSegmentHubs(t *testing.T) {
	tests := []struct {
		name     string
		src      string
		hubs     []string
		includes []string
	}{
		{"from_lock", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
`, []string{"pub_deps"}, nil},
		{"apparent name of use_repo", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub", dev_dependency = True)
pub.from_lock(
    name = "deps",  # the hub
    lock = "//app:pubspec.lock",
)
use_repo(pub, my_deps = "deps")
`, []string{"my_deps"}, nil},
		{"pub.package repositories are not hubs", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.package(name = "path", version = "1.9.1", sha256 = "x")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "path", "pub_deps")
`, []string{"pub_deps"}, nil},
		{"no use_repo", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
`, nil, nil},
		{"two hubs and rules_flutter's", `
pub = use_extension("//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "a", lock = "//a:pubspec.lock")
pub.from_lock(name = "b", lock = "//b:pubspec.lock")
use_repo(pub, "a", "b")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
`, []string{"a", "b", "deps"}, nil},
		{"tag and use_repo on two proxies of one extension", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "deps", lock = "//:pubspec.lock")
pub_dev = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub", dev_dependency = True)
use_repo(pub_dev, "deps")
`, []string{"deps"}, nil},
		{"another extension's tags", `
other = use_extension("@other//:extensions.bzl", "pub")
other.from_lock(name = "x", lock = "//:pubspec.lock")
use_repo(other, "x")
`, nil, nil},
		{"include and comments", `
# pub.from_lock(name = "commented")
include("//build:deps.MODULE.bazel")
`, nil, []string{"//build:deps.MODULE.bazel"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			hubs, includes := moduleSegmentHubs(tt.src)
			if !reflect.DeepEqual(hubs, tt.hubs) {
				t.Errorf("hubs = %q, want %q", hubs, tt.hubs)
			}
			if !reflect.DeepEqual(includes, tt.includes) {
				t.Errorf("includes = %q, want %q", includes, tt.includes)
			}
		})
	}
}

func TestReadModuleHubsFollowsInclude(t *testing.T) {
	root := t.TempDir()
	writeFile(t, root, "MODULE.bazel", `include("//build:deps.MODULE.bazel")`)
	writeFile(t, root, "build/deps.MODULE.bazel", `
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "deps", lock = "//:pubspec.lock")
use_repo(pub, "deps")
`)
	if m := readModuleHubs(root); !reflect.DeepEqual(m.hubs, []string{"deps"}) {
		t.Errorf("got %+v, want [deps]", m)
	}
	if m := readModuleHubs(t.TempDir()); len(m.hubs) != 0 {
		t.Errorf("no MODULE.bazel: got %+v", m)
	}
}

// pubLabels returns the labels Gazelle writes for path in each directory,
// with directives (nil for none) and what it logs.
func pubLabels(t *testing.T, module string, directives ...map[string]interface{}) ([]string, string) {
	t.Helper()
	root := t.TempDir()
	if module != "" {
		writeFile(t, root, "MODULE.bazel", module)
	}
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	flags := log.Flags()
	log.SetFlags(0)
	defer log.SetFlags(flags)

	d := &dartLang{}
	var got []string
	for _, exts := range directives {
		if exts == nil {
			exts = map[string]interface{}{}
		}
		c := &config.Config{RepoRoot: root, Exts: exts}
		got = append(got, d.pubLabel(c, "path").String(), d.pubLabel(c, "path").String())
	}
	return got, out.String()
}

func hubModule(hubs ...string) string {
	var b strings.Builder
	b.WriteString("pub = use_extension(\"@rules_dart//dart/pub:extensions.bzl\", \"pub\")\n")
	for _, h := range hubs {
		b.WriteString("pub.from_lock(name = \"" + h + "\", lock = \"//" + h + ":pubspec.lock\")\n")
		b.WriteString("use_repo(pub, \"" + h + "\")\n")
	}
	return b.String()
}

func TestPubLabel(t *testing.T) {
	set := func(v string) map[string]interface{} {
		return map[string]interface{}{pubDepsRepoDirective: v}
	}
	tests := []struct {
		name       string
		module     string
		directives []map[string]interface{}
		want       []string
		// log is a part of what is logged; "" for nothing.
		log []string
	}{
		{
			name:       "default hub",
			module:     hubModule("pub_deps"),
			directives: []map[string]interface{}{nil},
			want:       []string{"@pub_deps//:path", "@pub_deps//:path"},
		},
		{
			name:       "no MODULE.bazel: one repository per package",
			directives: []map[string]interface{}{nil},
			want:       []string{"@path", "@path"},
		},
		{
			name:       "the one hub of another name",
			module:     hubModule("deps"),
			directives: []map[string]interface{}{nil},
			want:       []string{"@deps//:path", "@deps//:path"},
		},
		{
			name:       "two hubs, one of them pub_deps",
			module:     hubModule("pub_deps", "tools"),
			directives: []map[string]interface{}{nil},
			want:       []string{"@pub_deps//:path", "@pub_deps//:path"},
		},
		{
			name:       "two hubs: warn, keep one repository per package",
			module:     hubModule("a", "b"),
			directives: []map[string]interface{}{nil},
			want:       []string{"@path", "@path"},
			log:        []string{"several pub hubs (@a, @b)", "`# gazelle:dart_pub_deps_repo <hub>`", "`# gazelle:dart_pub_deps_repo` set empty"},
		},
		{
			name:       "no hub: one repository per package",
			module:     `bazel_dep(name = "rules_dart")`,
			directives: []map[string]interface{}{nil},
			want:       []string{"@path", "@path"},
		},
		{
			name:       "directive",
			module:     hubModule("a", "b"),
			directives: []map[string]interface{}{set("b")},
			want:       []string{"@b//:path", "@b//:path"},
		},
		{
			name:       "directive names a hub MODULE.bazel lacks",
			module:     hubModule("a"),
			directives: []map[string]interface{}{set("c")},
			want:       []string{"@c//:path", "@c//:path"},
		},
		{
			name:       "empty directive: one repository per package",
			module:     `pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")` + "\n" + `pub.package(name = "path", version = "1.9.1", sha256 = "x")` + "\nuse_repo(pub, \"path\")\n",
			directives: []map[string]interface{}{set("")},
			want:       []string{"@path", "@path"},
		},
		{
			name:       "a subdirectory's own value",
			module:     hubModule("pub_deps"),
			directives: []map[string]interface{}{nil, set(""), set("pub_deps")},
			want:       []string{"@pub_deps//:path", "@pub_deps//:path", "@path", "@path", "@pub_deps//:path", "@pub_deps//:path"},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, logged := pubLabels(t, tt.module, tt.directives...)
			if !reflect.DeepEqual(got, tt.want) {
				t.Errorf("labels = %q, want %q", got, tt.want)
			}
			if len(tt.log) == 0 && logged != "" {
				t.Errorf("logged %q, want nothing", logged)
			}
			for _, part := range tt.log {
				if !strings.Contains(logged, part) {
					t.Errorf("logged %q, want it to contain %q", logged, part)
				}
			}
			if n := strings.Count(logged, "\n"); n > 1 {
				t.Errorf("logged %d lines, want one: %q", n, logged)
			}
		})
	}
}

func TestBuildRunnerSettingFollowsPubHub(t *testing.T) {
	// No hub found: code generation keeps its default hub.
	if hub, _ := (&dartLang{}).buildRunnerSetting(&config.Config{RepoRoot: t.TempDir(), Exts: map[string]interface{}{}}); hub != defaultHub {
		t.Errorf("no MODULE.bazel: got %q, want %q", hub, defaultHub)
	}

	root := t.TempDir()
	writeFile(t, root, "MODULE.bazel", hubModule("deps"))
	d := &dartLang{}
	cases := []struct {
		exts     map[string]interface{}
		hub      string
		explicit bool
	}{
		{map[string]interface{}{}, "deps", false},
		{map[string]interface{}{pubDepsRepoDirective: "tools"}, "tools", false},
		{map[string]interface{}{pubDepsRepoDirective: ""}, "", false},
		{map[string]interface{}{pubDepsRepoDirective: "", buildRunnerDirective: "deps"}, "deps", true},
		{map[string]interface{}{buildRunnerDirective: buildRunnerOff}, "", true},
	}
	for _, tc := range cases {
		hub, explicit := d.buildRunnerSetting(&config.Config{RepoRoot: root, Exts: tc.exts})
		if hub != tc.hub || explicit != tc.explicit {
			t.Errorf("%v: got (%q, %v), want (%q, %v)", tc.exts, hub, explicit, tc.hub, tc.explicit)
		}
	}
}

func writeFile(t *testing.T, root, rel, content string) {
	t.Helper()
	p := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}
