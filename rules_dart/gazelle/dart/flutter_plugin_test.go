package dart

import (
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/resolve"
)

func TestFlutterPluginFromFacts(t *testing.T) {
	root := t.TempDir()
	pluginDir := filepath.Join(root, "plugins", "device_bridge")
	writeFile(t, pluginDir, "pubspec.yaml", `name: device_bridge
dependencies:
  flutter:
    sdk: flutter
flutter:
  plugin:
    platforms:
      android:
        package: com.example.device_bridge
        pluginClass: DeviceBridgePlugin
      ios:
        pluginClass: DeviceBridgePlugin
      linux:
        pluginClass: DeviceBridgeLinuxPlugin
`)
	writeFile(t, pluginDir, "lib/device_bridge.dart", "library;\n")
	writeFile(t, pluginDir, "linux/device_bridge_plugin.cc", "// linux\n")
	writeFile(t, pluginDir, "linux/include/device_bridge/device_bridge_plugin.h", "// hdr\n")
	writeFile(t, pluginDir, "ios/Classes/DeviceBridgePlugin.swift", "// ios\n")
	writeFile(t, pluginDir, "ios/Classes/PrivacyInfo.xcprivacy", "<plist/>\n")

	factsFile := filepath.Join(root, "plugins.json")
	writeFile(t, root, "plugins.json", `{
  "version": 1,
  "plugins": {
    "plugins/device_bridge": {
      "package_name": "device_bridge",
      "plugin_platforms_json": "{\"android\":{\"package\":\"com.example.device_bridge\",\"pluginClass\":\"DeviceBridgePlugin\"},\"ios\":{\"pluginClass\":\"DeviceBridgePlugin\"},\"linux\":{\"pluginClass\":\"DeviceBridgeLinuxPlugin\"}}",
      "apple_macos_srcs": [],
      "apple_macos_includes": [],
      "apple_macos_manifests": [],
      "apple_ios_srcs": ["ios/Classes"],
      "apple_ios_includes": [],
      "apple_ios_manifests": ["ios/Classes/PrivacyInfo.xcprivacy"],
      "linux_src_dir": "linux",
      "windows_src_dir": ""
    }
  }
}`)

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}
	d := &dartLang{pluginFactsFlag: factsFile}

	res := d.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pluginDir,
		Rel:    "plugins/device_bridge",
		File:   buildFile(t, "flutter_library(name = \"device_bridge\", package_name = \"device_bridge\", srcs = [\"lib/device_bridge.dart\"])\n"),
	}, nil, "device_bridge", []scannedFile{{Path: "lib/device_bridge.dart", Dart: true}}, map[string]bool{})

	if len(res.Empty) != 1 || res.Empty[0].Kind() != "flutter_library" || res.Empty[0].Name() != "device_bridge" {
		t.Errorf("Empty = %+v, want flutter_library device_bridge transition", res.Empty)
	}
	if len(res.Gen) != 3 {
		t.Fatalf("Gen len = %d, want 3 (flutter_plugin, flutter_linux_plugin_library, flutter_apple_plugin_library)", len(res.Gen))
	}

	pluginRule := res.Gen[0]
	if pluginRule.Kind() != "flutter_plugin" || pluginRule.Name() != "device_bridge" {
		t.Fatalf("Gen[0] = (%s, %s), want (flutter_plugin, device_bridge)", pluginRule.Kind(), pluginRule.Name())
	}
	if got := pluginRule.AttrStrings("linux_libs"); !reflect.DeepEqual(got, []string{":device_bridge_linux"}) {
		t.Errorf("linux_libs = %v", got)
	}
	if !strings.Contains(pluginRule.AttrString("plugin_platforms_json"), `"com.example.device_bridge"`) {
		t.Errorf("plugin_platforms_json = %q", pluginRule.AttrString("plugin_platforms_json"))
	}
	rendered := renderRule(t, pluginRule)
	for _, want := range []string{
		`plugin_platforms_json =`,
		`apple_libs = select({`,
		`":device_bridge_apple_ios"`,
		`apple_privacy_files = select({`,
		`"ios/Classes/PrivacyInfo.xcprivacy"`,
		`@rules_flutter//flutter/private/settings:plugins_from_model_on`,
	} {
		if !strings.Contains(rendered, want) {
			t.Errorf("rendered flutter_plugin missing %q:\n%s", want, rendered)
		}
	}

	linuxLib := res.Gen[1]
	if linuxLib.Kind() != "flutter_linux_plugin_library" || linuxLib.Name() != "device_bridge_linux" {
		t.Errorf("Gen[1] = (%s, %s)", linuxLib.Kind(), linuxLib.Name())
	}
	appleLib := res.Gen[2]
	if appleLib.Kind() != "flutter_apple_plugin_library" || appleLib.Name() != "device_bridge_apple_ios" {
		t.Errorf("Gen[2] = (%s, %s)", appleLib.Kind(), appleLib.Name())
	}
	if appleLib.AttrString("platform") != "ios" || appleLib.AttrString("module_name") != "device_bridge" {
		t.Errorf("appleLib attrs platform=%q module_name=%q", appleLib.AttrString("platform"), appleLib.AttrString("module_name"))
	}

	specs := d.Imports(c, pluginRule, nil)
	if !reflect.DeepEqual(specs, []resolve.ImportSpec{{Lang: dartName, Imp: "device_bridge"}}) {
		t.Errorf("Imports(flutter_plugin) = %+v", specs)
	}
}

func TestFlutterPluginWithoutFactsIsAnError(t *testing.T) {
	root := t.TempDir()
	pluginDir := filepath.Join(root, "plugins", "device_bridge")
	writeFile(t, pluginDir, "pubspec.yaml", `name: device_bridge
dependencies:
  flutter:
    sdk: flutter
flutter:
  plugin:
    platforms:
      linux:
        pluginClass: DeviceBridgeLinuxPlugin
`)
	writeFile(t, pluginDir, "lib/device_bridge.dart", "library;\n")

	c := config.New()
	c.RepoRoot = root
	c.Exts = map[string]interface{}{flutterRulesDirective: true}
	d := &dartLang{pluginFactsFlag: filepath.Join(root, "missing", "plugins.json")}
	d.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    pluginDir,
		Rel:    "plugins/device_bridge",
		File:   buildFile(t, ""),
	}, nil, "device_bridge", []scannedFile{{Path: "lib/device_bridge.dart", Dart: true}}, map[string]bool{})

	if len(d.fatal) != 1 ||
		!strings.Contains(d.fatal[0], "dart: plugins/device_bridge: pubspec.yaml declares flutter.plugin") ||
		!strings.Contains(d.fatal[0], "cannot read Flutter plugin metadata") {
		t.Errorf("fatal = %q, want one error naming the plugin package and the unreadable metadata", d.fatal)
	}

	// A Flutter package that is no plugin needs no plugin metadata.
	appDir := filepath.Join(root, "apps", "app")
	writeFile(t, appDir, "pubspec.yaml", "name: app\ndependencies:\n  flutter:\n    sdk: flutter\n")
	writeFile(t, appDir, "lib/app.dart", "library;\n")
	d = &dartLang{pluginFactsFlag: filepath.Join(root, "missing", "plugins.json")}
	d.codegenRules(language.GenerateArgs{
		Config: c,
		Dir:    appDir,
		Rel:    "apps/app",
		File:   buildFile(t, ""),
	}, nil, "app", []scannedFile{{Path: "lib/app.dart", Dart: true}}, map[string]bool{})
	if len(d.fatal) != 0 {
		t.Errorf("fatal = %q, want none for a package that is no plugin", d.fatal)
	}
}

func TestDesktopPluginLibraryIncludesOnlyAnExistingIncludeDir(t *testing.T) {
	pkgDir := t.TempDir()
	writeFile(t, pkgDir, "linux/plugin.cc", "// linux\n")
	writeFile(t, pkgDir, "windows/plugin.cpp", "// windows\n")
	writeFile(t, pkgDir, "windows/include/plugin/plugin.h", "// hdr\n")

	linux := desktopPluginLibraryRule("flutter_linux_plugin_library", "p_linux", pkgDir, "linux", buildFile(t, ""))
	if linux == nil {
		t.Fatal("no flutter_linux_plugin_library")
	}
	if linux.Attr("includes") != nil {
		t.Errorf("linux includes = %v, want none: linux/include does not exist", linux.AttrStrings("includes"))
	}
	windows := desktopPluginLibraryRule("flutter_windows_plugin_library", "p_windows", pkgDir, "windows", buildFile(t, ""))
	if windows == nil {
		t.Fatal("no flutter_windows_plugin_library")
	}
	if got := windows.AttrStrings("includes"); !reflect.DeepEqual(got, []string{"windows/include"}) {
		t.Errorf("windows includes = %v, want [windows/include]", got)
	}
}
