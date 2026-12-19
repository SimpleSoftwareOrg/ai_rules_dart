package dart

import "github.com/bazelbuild/bazel-gazelle/rule"

var dartKinds = map[string]rule.KindInfo{
	"dart_library": {
		MatchAttrs:    []string{"srcs"},
		NonEmptyAttrs: map[string]bool{"srcs": true},
		MergeableAttrs: map[string]bool{
			"srcs":             true,
			"deps":             true,
			"package_name":     true,
			"language_version": true,
			"package":          true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"flutter_library": {
		MatchAttrs:    []string{"srcs"},
		NonEmptyAttrs: map[string]bool{"srcs": true},
		MergeableAttrs: map[string]bool{
			"srcs":             true,
			"deps":             true,
			"package_name":     true,
			"language_version": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"flutter_application": {
		MatchAttrs:    []string{"main"},
		NonEmptyAttrs: map[string]bool{"main": true},
		MergeableAttrs: map[string]bool{
			"main":         true,
			"srcs":         true,
			"deps":         true,
			"package_name": true,
			"pubspec_srcs": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"flutter_plugin": {
		MatchAttrs: []string{"srcs"},
		MergeableAttrs: map[string]bool{
			"srcs":                  true,
			"deps":                  true,
			"data":                  true,
			"package_name":          true,
			"plugin_platforms_json": true,
			"apple_libs":            true,
			"apple_privacy_files":   true,
			"linux_libs":            true,
			"windows_libs":          true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"flutter_linux_plugin_library": {
		NonEmptyAttrs: map[string]bool{"srcs": true},
		MergeableAttrs: map[string]bool{
			"srcs":       true,
			"hdrs":       true,
			"includes":   true,
			"visibility": true,
		},
	},
	"flutter_windows_plugin_library": {
		NonEmptyAttrs: map[string]bool{"srcs": true},
		MergeableAttrs: map[string]bool{
			"srcs":       true,
			"hdrs":       true,
			"includes":   true,
			"visibility": true,
		},
	},
	"flutter_apple_plugin_library": {
		NonEmptyAttrs: map[string]bool{"srcs": true},
		MergeableAttrs: map[string]bool{
			"srcs":        true,
			"includes":    true,
			"module_name": true,
			"platform":    true,
			"visibility":  true,
		},
	},
	// The package's one declaration of its name, in split mode (split.go).
	"dart_package_metadata": {
		NonEmptyAttrs:  map[string]bool{"package_name": true},
		MergeableAttrs: map[string]bool{"package_name": true, "language_version": true},
	},
	"dart_binary": {
		MatchAttrs:    []string{"main"},
		NonEmptyAttrs: map[string]bool{"main": true},
		MergeableAttrs: map[string]bool{
			"main": true,
			"srcs": true,
			"deps": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"dart_test": {
		MatchAttrs:    []string{"main"},
		NonEmptyAttrs: map[string]bool{"main": true},
		MergeableAttrs: map[string]bool{
			"main": true,
			"srcs": true,
			"deps": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	"flutter_test": {
		MatchAttrs:    []string{"main"},
		NonEmptyAttrs: map[string]bool{"main": true},
		MergeableAttrs: map[string]bool{
			"main":         true,
			"srcs":         true,
			"deps":         true,
			"package_name": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	// One per Dart package whose lock has builders (build_runner.go), in the
	// package's own BUILD file. It matches whatever its name.
	"dart_build_runner": {
		MatchAny:      true,
		NonEmptyAttrs: map[string]bool{"outs": true},
		MergeableAttrs: map[string]bool{
			"outs":        true,
			"deps":        true,
			"runner":      true,
			"sdk_summary": true,
		},
		ResolveAttrs: map[string]bool{"deps": true},
	},
	// The Flutter SDK summary of a package whose dart_build_runner needs one.
	"build_runner_sdk_summary": {
		NonEmptyAttrs:  map[string]bool{"embedder": true},
		MergeableAttrs: map[string]bool{"embedder": true, "runner": true},
	},
	// One per analysis_options.yaml, and the root's list of them. The config
	// matches by name alone: there is one per repository.
	"dart_analysis_options": {
		MatchAttrs:     []string{"src"},
		NonEmptyAttrs:  map[string]bool{"src": true},
		MergeableAttrs: map[string]bool{"src": true, "deps": true},
		ResolveAttrs:   map[string]bool{"deps": true},
	},
	// Never "empty": an empty config is valid (SDK defaults) and `.bazelrc`
	// files name it, so Gazelle must not delete it.
	"dart_analysis_config": {
		MergeableAttrs: map[string]bool{"options": true},
	},
}
