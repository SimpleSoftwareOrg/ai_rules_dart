// Package dart implements a Gazelle language extension for Dart.
//
// It generates dart_library, dart_binary, and dart_test BUILD targets
// from Dart source files by parsing import statements and applying
// Dart package conventions.
package dart

import (
	"flag"
	"fmt"
	"log"
	"strings"
	"sync"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

const dartName = "dart"

// dartLang implements language.Language for Dart.
type dartLang struct {
	analysis analysisState
	// factsFlag is -dart_build_runner_facts: a builders.json to read instead
	// of the hub's in the runfiles.
	factsFlag string
	// facts caches each hub's builder facts for the run.
	facts map[string]*factsResult
	// pluginFactsFlag is -flutter_plugin_facts: a plugins.json to read
	// instead of the hub's in the runfiles.
	pluginFactsFlag string
	// pluginFacts caches each hub's Flutter plugin metadata for the run.
	pluginFacts map[string]*pluginFactsResult
	// hubs caches the hub of each value of `dart_pub_deps_repo` (pub_hub.go),
	// and module the pub hubs of the root MODULE.bazel.
	hubs   map[string]*hubChoice
	module *moduleHubs
	// localMu protects localPkgs (pub_workspace.go).
	localMu   sync.Mutex
	localPkgs *localPackageIndex
	// oldBuilds holds, per package root, the BUILD files below the package
	// with Dart rules; fatal the other problems that stop the run
	// (package.go).
	oldBuilds map[string]map[string]bool
	fatal     []string
}

// NewLanguage creates a new Dart language extension for Gazelle.
func NewLanguage() language.Language {
	return &dartLang{}
}

func (*dartLang) Name() string { return dartName }

func (d *dartLang) RegisterFlags(fs *flag.FlagSet, cmd string, c *config.Config) {
	fs.StringVar(&d.factsFlag, "dart_build_runner_facts", "",
		"builder facts (a pub hub's build_runner/builders.json) to read instead of the hub's in the runfiles; "+
			"relative to the repository root")
	fs.StringVar(&d.pluginFactsFlag, "flutter_plugin_facts", "",
		"Flutter plugin metadata JSON (a pub hub's flutter/plugins.json) to read instead of the hub's in the runfiles; "+
			"relative to the repository root")
}
func (*dartLang) CheckFlags(fs *flag.FlagSet, c *config.Config) error { return nil }

func (*dartLang) KnownDirectives() []string {
	return []string{
		"dart_package_name",
		pubDepsRepoDirective,
		buildRunnerDirective,
		splitLimitDirective,
		perDirectoryDirective,
		flutterRulesDirective,
		flutterPubspecSrcsDirective,
		testKindDirective,
	}
}

// `# gazelle:dart_per_directory` writes a BUILD file per directory of a Dart
// package, the layout before rules_dart 1.0, instead of the package's rules in
// the BUILD file beside its pubspec.yaml (generateWholePackage). `false` or
// `off` switches it off again below.
const perDirectoryDirective = "dart_per_directory"

// parseBoolDirective reads a boolean directive's value: none, true or on
// switch it on, false or off switch it off.
func parseBoolDirective(value, rel, directive string) bool {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "", "true", "on":
		return true
	case "false", "off":
		return false
	}
	log.Printf("dart: %s: # gazelle:%s %q: expected no value, true or false; taken as true",
		rootLabel(rel), directive, value)
	return true
}

func (d *dartLang) Configure(c *config.Config, rel string, f *rule.File) {
	if f == nil {
		return
	}
	for _, dDirective := range f.Directives {
		switch dDirective.Key {
		case "dart_package_name":
			// Store custom package name override in config
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts["dart_package_name"] = dDirective.Value
		case pubDepsRepoDirective:
			// The pub hub of the labels (pub_hub.go); empty for one
			// repository per package.
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[pubDepsRepoDirective] = strings.TrimSpace(dDirective.Value)
		case perDirectoryDirective:
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[perDirectoryDirective] = parseBoolDirective(dDirective.Value, rel, perDirectoryDirective)
		case flutterRulesDirective:
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[flutterRulesDirective] = parseBoolDirective(dDirective.Value, rel, flutterRulesDirective)
		case flutterPubspecSrcsDirective:
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[flutterPubspecSrcsDirective] = parseBoolDirective(dDirective.Value, rel, flutterPubspecSrcsDirective)
		case testKindDirective:
			val, ok := parseTestKind(dDirective.Value)
			if !ok {
				d.fatal = append(d.fatal, fmt.Sprintf("dart: %s: # gazelle:%s %q: expected flutter_test, dart_test, or empty",
					rootLabel(rel), testKindDirective, dDirective.Value))
				continue
			}
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[testKindDirective] = val
		case splitLimitDirective:
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[splitLimitDirective] = parseSplitLimit(dDirective.Value, rel)
		case buildRunnerDirective:
			// The hub whose builders apply here, or "off".
			if c.Exts == nil {
				c.Exts = make(map[string]interface{})
			}
			c.Exts[buildRunnerDirective] = strings.TrimSpace(dDirective.Value)
		}
	}
}

func (*dartLang) Kinds() map[string]rule.KindInfo {
	return dartKinds
}

func (d *dartLang) Loads() []rule.LoadInfo {
	return d.ApparentLoads(nil)
}

func apparentRepo(moduleToApparentName func(string) string, moduleName, fallback string) string {
	if moduleToApparentName != nil {
		if name := moduleToApparentName(moduleName); name != "" {
			return name
		}
		if name := moduleToApparentName(fallback); name != "" {
			return name
		}
	}
	return fallback
}

func (*dartLang) ApparentLoads(moduleToApparentName func(string) string) []rule.LoadInfo {
	rulesDart := apparentRepo(moduleToApparentName, "ai_rules_dart", "rules_dart")
	rulesFlutter := apparentRepo(moduleToApparentName, "ai_rules_flutter", "rules_flutter")
	return []rule.LoadInfo{
		{
			Name:    "@" + rulesDart + "//dart:defs.bzl",
			Symbols: []string{"dart_library", "dart_binary", "dart_test", "dart_build_runner", "build_runner_sdk_summary", "dart_analysis_options", "dart_analysis_config", "dart_package_metadata"},
		},
		{
			Name:    "@" + rulesFlutter + "//flutter:defs.bzl",
			Symbols: []string{"flutter_library", "flutter_test", "flutter_application", "flutter_plugin"},
		},
		{
			Name:    "@" + rulesFlutter + "//flutter:linux.bzl",
			Symbols: []string{"flutter_linux_plugin_library"},
		},
		{
			Name:    "@" + rulesFlutter + "//flutter:windows.bzl",
			Symbols: []string{"flutter_windows_plugin_library"},
		},
		{
			Name:    "@" + rulesFlutter + "//flutter:macos.bzl",
			Symbols: []string{"flutter_apple_plugin_library"},
		},
	}
}

func (*dartLang) Fix(c *config.Config, f *rule.File) {}
