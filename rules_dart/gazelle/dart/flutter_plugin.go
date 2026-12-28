package dart

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
	"github.com/bazelbuild/rules_go/go/runfiles"
)

const pluginFactsPath = "flutter/plugins.json"

type flutterPluginFacts struct {
	Version int                         `json:"version"`
	Plugins map[string]flutterPluginDef `json:"plugins"`
	Error   string                      `json:"error"`
}

type flutterPluginDef struct {
	PackageName         string   `json:"package_name"`
	PluginPlatformsJSON string   `json:"plugin_platforms_json"`
	AppleMacOSSrcs      []string `json:"apple_macos_srcs"`
	AppleMacOSIncludes  []string `json:"apple_macos_includes"`
	AppleMacOSManifests []string `json:"apple_macos_manifests"`
	AppleIOSSrcs        []string `json:"apple_ios_srcs"`
	AppleIOSIncludes    []string `json:"apple_ios_includes"`
	AppleIOSManifests   []string `json:"apple_ios_manifests"`
	LinuxSrcDir         string   `json:"linux_src_dir"`
	WindowsSrcDir       string   `json:"windows_src_dir"`
}

type pluginFactsResult struct {
	plugins map[string]flutterPluginDef
	loaded  bool
	err     error
}

func (d *dartLang) pluginFactsHub(c *config.Config) string {
	hc := d.pubHub(c)
	if !hc.perPackage && hc.hub != "" {
		return hc.hub
	}
	return defaultHub
}

func (d *dartLang) loadPluginFacts(c *config.Config, hub string) *pluginFactsResult {
	var file string
	if d.pluginFactsFlag != "" {
		file = d.pluginFactsFlag
		if !filepath.IsAbs(file) {
			file = filepath.Join(c.RepoRoot, file)
		}
	} else {
		p, err := runfiles.RlocationFrom(hub+"/"+pluginFactsPath, "")
		if err != nil {
			return &pluginFactsResult{
				err: fmt.Errorf("cannot find @%s//%s in the runfiles of the gazelle target (add it to the target's `data`): %v",
					hub, strings.Replace(pluginFactsPath, "/", ":", 1), err),
			}
		}
		file = p
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return &pluginFactsResult{
			err: fmt.Errorf("cannot read Flutter plugin metadata %s: %v", file, err),
		}
	}
	var facts flutterPluginFacts
	if err := json.Unmarshal(data, &facts); err != nil {
		return &pluginFactsResult{
			err: fmt.Errorf("%s: %v", file, err),
		}
	}
	if facts.Version != 1 {
		return &pluginFactsResult{
			err: fmt.Errorf("%s: version %d of Flutter plugin metadata is not one this Gazelle reads (1)", file, facts.Version),
		}
	}
	if facts.Error != "" {
		return &pluginFactsResult{
			err: fmt.Errorf("hub %q: %s", hub, facts.Error),
		}
	}
	return &pluginFactsResult{plugins: facts.Plugins, loaded: true}
}

func (d *dartLang) pluginEntryFor(c *config.Config, rel string) (def flutterPluginDef, ok bool, factsLoaded bool, loadErr error, hub string) {
	hub = d.pluginFactsHub(c)
	if d.pluginFacts == nil {
		d.pluginFacts = map[string]*pluginFactsResult{}
	}
	cacheKey := hub
	if d.pluginFactsFlag != "" {
		cacheKey = "flag:" + d.pluginFactsFlag
	}
	res, cached := d.pluginFacts[cacheKey]
	if !cached {
		res = d.loadPluginFacts(c, hub)
		d.pluginFacts[cacheKey] = res
	}
	if !res.loaded {
		return flutterPluginDef{}, false, false, res.err, hub
	}
	key := rel
	if key == "." {
		key = ""
	}
	entry, found := res.plugins[key]
	return entry, found, true, nil, hub
}

// buildFlutterApplicationRule emits a `flutter_application` target for a
// Flutter package containing `lib/main.dart` with top-level `main()`, keeping
// any existing target's custom name and tags and honoring
// `# gazelle:flutter_pubspec_srcs`. A new target is tagged `manual`.
func buildFlutterApplicationRule(args language.GenerateArgs, pkgName string, files []scannedFile, libPresent bool) (*rule.Rule, *importSet) {
	if !libPresent {
		return nil, nil
	}
	var hasLibMain bool
	var otherMains []string
	for _, f := range files {
		if f.Split || !f.Dart || !strings.HasPrefix(f.Path, "lib/") || !f.HasMain || f.PartOf != "" {
			continue
		}
		if f.Path == "lib/main.dart" {
			hasLibMain = true
		} else {
			otherMains = append(otherMains, f.Path)
		}
	}
	sort.Strings(otherMains)
	if !hasLibMain {
		if len(otherMains) > 0 {
			log.Printf("dart: %s: found main() entry files under lib/ (%s) without lib/main.dart; skipping flutter_application",
				rootLabel(args.Rel), strings.Join(otherMains, ", "))
		}
		return nil, nil
	}
	if len(otherMains) > 0 {
		log.Printf("dart: %s: found extra main() entry files under lib/ (%s); writing flutter_application for lib/main.dart only",
			rootLabel(args.Rel), strings.Join(otherMains, ", "))
	}

	var existingApp *rule.Rule
	if args.File != nil {
		for _, old := range args.File.Rules {
			if hasKind(args.Config, old, "flutter_application") &&
				(mainPath(old) == "lib/main.dart" || old.Name() == pkgName+"_application") {
				existingApp = old
				break
			}
		}
	}
	if existingApp != nil && existingApp.ShouldKeep() {
		return nil, nil
	}
	appName := pkgName + "_application"
	if existingApp != nil {
		appName = existingApp.Name()
	}

	r := rule.NewRule("flutter_application", appName)
	r.SetAttr("package_name", pkgName)
	r.SetAttr("main", "lib/main.dart")
	if existingApp == nil {
		// Only a new target: a pattern such as `//...` would otherwise compile the app for release. An existing
		// target keeps the tags it has, also none.
		r.SetAttr("tags", []string{"manual"})
	}
	if flutterPubspecSrcsEnabled(args.Config) {
		if patterns := pubspecSrcsFromPackage(args.Dir); len(patterns) > 0 {
			r.SetAttr("pubspec_srcs", rule.GlobValue{Patterns: patterns})
		}
		replaceGlobAttr(existingApp, r, "pubspec_srcs")
	} else if existingApp != nil {
		if prev := existingApp.Attr("pubspec_srcs"); prev != nil {
			r.SetAttr("pubspec_srcs", prev)
		}
	}
	imports := newImportSet("")
	imports.preferFlutterHub = true
	imports.local = append(imports.local, ":"+pkgName)
	return r, imports
}

// buildFlutterPluginRules generates `flutter_plugin` plus any per-platform
// native plugin libraries described by def (from `@<hub>//flutter:plugins.json`).
func buildFlutterPluginRules(
	args language.GenerateArgs,
	def flutterPluginDef,
	pkgName string,
	libSrcs []string,
	libImports *importSet,
) (gen []*rule.Rule, imports []*importSet, empty []*rule.Rule, skip bool) {
	for _, oldKind := range []string{"flutter_library", "dart_library"} {
		s, e := transitionRules(args.Config, args.File, oldKind, func(old *rule.Rule) bool {
			return old.Name() == pkgName || old.AttrString("package_name") == pkgName
		})
		if s {
			skip = true
		}
		empty = append(empty, e...)
	}
	if skip {
		return nil, nil, empty, true
	}

	r := rule.NewRule("flutter_plugin", pkgName)
	if len(libSrcs) > 0 {
		sort.Strings(libSrcs)
		r.SetAttr("srcs", libSrcs)
	} else {
		r.SetAttr("srcs", []string{})
	}
	r.SetAttr("package_name", pkgName)
	r.SetAttr("plugin_platforms_json", def.PluginPlatformsJSON)

	dataPatterns := []string{"pubspec.yaml"}
	if flutterPubspecSrcsEnabled(args.Config) {
		dataPatterns = append(dataPatterns, pubspecSrcsFromPackage(args.Dir)...)
	}
	if len(dataPatterns) == 1 {
		r.SetAttr("data", dataPatterns)
	} else {
		r.SetAttr("data", rule.GlobValue{Patterns: dataPatterns})
	}
	existingPlugin := ruleNamed(args.File, pkgName)
	replaceGlobAttr(existingPlugin, r, "data")

	if def.LinuxSrcDir != "" {
		if lib := desktopPluginLibraryRule("flutter_linux_plugin_library", pkgName+"_linux", args.Dir, def.LinuxSrcDir, args.File); lib != nil {
			gen = append(gen, lib)
			imports = append(imports, nil)
			r.SetAttr("linux_libs", []string{":" + pkgName + "_linux"})
		}
	}
	if def.WindowsSrcDir != "" {
		if lib := desktopPluginLibraryRule("flutter_windows_plugin_library", pkgName+"_windows", args.Dir, def.WindowsSrcDir, args.File); lib != nil {
			gen = append(gen, lib)
			imports = append(imports, nil)
			r.SetAttr("windows_libs", []string{":" + pkgName + "_windows"})
		}
	}
	var macosLib, iosLib *rule.Rule
	if len(def.AppleMacOSSrcs) > 0 {
		macosLib = applePluginLibraryRule(pkgName+"_apple_macos", pkgName, "macos", args.Dir, def.AppleMacOSSrcs, def.AppleMacOSIncludes, args.File)
		if macosLib != nil {
			gen = append(gen, macosLib)
			imports = append(imports, nil)
		}
	}
	if len(def.AppleIOSSrcs) > 0 {
		iosLib = applePluginLibraryRule(pkgName+"_apple_ios", pkgName, "ios", args.Dir, def.AppleIOSSrcs, def.AppleIOSIncludes, args.File)
		if iosLib != nil {
			gen = append(gen, iosLib)
			imports = append(imports, nil)
		}
	}
	if macosLib != nil || iosLib != nil {
		macosTargets := []string{}
		if macosLib != nil {
			macosTargets = []string{":" + pkgName + "_apple_macos"}
		}
		iosTargets := []string{}
		if iosLib != nil {
			iosTargets = []string{":" + pkgName + "_apple_ios"}
		}
		r.SetAttr("apple_libs", applePlatformSelect(macosTargets, iosTargets))
	}
	if len(def.AppleMacOSManifests) > 0 || len(def.AppleIOSManifests) > 0 {
		r.SetAttr("apple_privacy_files", applePlatformSelect(def.AppleMacOSManifests, def.AppleIOSManifests))
	}

	r.SetAttr("visibility", []string{"//visibility:public"})
	// Emit flutter_plugin first (before native helper sub-targets).
	outGen := append([]*rule.Rule{r}, gen...)
	outImports := append([]*importSet{libImports}, imports...)
	return outGen, outImports, empty, false
}

func desktopPluginLibraryRule(kind, name, pkgDir, srcDir string, f *rule.File) *rule.Rule {
	srcExts := []string{".cc", ".cpp", ".c"}
	hdrExts := []string{".h", ".hh", ".hpp"}
	srcPatterns := matchingExtPatterns(pkgDir, []string{srcDir}, srcExts)
	if len(srcPatterns) == 0 {
		return nil
	}
	old := ruleNamed(f, name)
	if old != nil && old.ShouldKeep() {
		return nil
	}
	r := rule.NewRule(kind, name)
	excludes := []string{srcDir + "/example/**", srcDir + "/test/**"}
	sort.Strings(excludes)
	r.SetAttr("srcs", rule.GlobValue{
		Patterns: srcPatterns,
		Excludes: excludes,
	})
	replaceGlobAttr(old, r, "srcs")
	if hdrPatterns := matchingExtPatterns(pkgDir, []string{srcDir}, hdrExts); len(hdrPatterns) > 0 {
		r.SetAttr("hdrs", rule.GlobValue{
			Patterns: hdrPatterns,
			Excludes: excludes,
		})
		replaceGlobAttr(old, r, "hdrs")
	}
	if info, err := os.Stat(filepath.Join(pkgDir, srcDir, "include")); err == nil && info.IsDir() {
		r.SetAttr("includes", []string{srcDir + "/include"})
	}
	r.SetAttr("visibility", []string{"//visibility:public"})
	return r
}

func applePluginLibraryRule(name, pkgName, platform, pkgDir string, srcDirs, includeDirs []string, f *rule.File) *rule.Rule {
	patterns := matchingExtPatterns(pkgDir, srcDirs, []string{".swift", ".m", ".mm", ".h"})
	if len(patterns) == 0 {
		return nil
	}
	old := ruleNamed(f, name)
	if old != nil && old.ShouldKeep() {
		return nil
	}
	var excludes []string
	for _, d := range srcDirs {
		excludes = append(excludes, d+"/example/**", d+"/test/**")
	}
	sort.Strings(excludes)
	sort.Strings(patterns)
	r := rule.NewRule("flutter_apple_plugin_library", name)
	r.SetAttr("srcs", rule.GlobValue{
		Patterns: patterns,
		Excludes: excludes,
	})
	replaceGlobAttr(old, r, "srcs")
	if len(includeDirs) > 0 {
		r.SetAttr("includes", includeDirs)
	}
	r.SetAttr("module_name", pkgName)
	r.SetAttr("platform", platform)
	r.SetAttr("visibility", []string{"//visibility:public"})
	return r
}

// replaceGlobAttr prepares an existing glob(...) attribute on old for clean
// replacement by next (Gazelle's default merger cannot merge two glob calls
// and keeps the stale one). Honors `# keep` on the attribute.
func replaceGlobAttr(old, next *rule.Rule, attr string) {
	if old == nil || old.Attr(attr) == nil {
		return
	}
	if hasKeep(old, attr) {
		next.SetAttr(attr, old.Attr(attr))
		return
	}
	old.DelAttr(attr)
}

func matchingExtPatterns(pkgDir string, srcDirs, exts []string) []string {
	var patterns []string
	for _, d := range srcDirs {
		root := filepath.Join(pkgDir, filepath.FromSlash(d))
		for _, ext := range exts {
			if dirHasAnyExt(root, []string{ext}) {
				patterns = append(patterns, d+"/**/*"+ext)
			}
		}
	}
	return patterns
}

func applePlatformSelect(macosVals, iosVals []string) rule.SelectStringListValue {
	if macosVals == nil {
		macosVals = []string{}
	}
	if iosVals == nil {
		iosVals = []string{}
	}
	return rule.SelectStringListValue{
		"@platforms//os:macos": macosVals,
		"@platforms//os:ios":   iosVals,
		"@rules_flutter//flutter/private/settings:plugins_from_model_on": {},
		"//conditions:default": {},
	}
}

func dirHasAnyExt(root string, exts []string) bool {
	found := false
	_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if rel, relErr := filepath.Rel(root, p); relErr == nil && (rel == "test" || rel == "example") {
				return filepath.SkipDir
			}
			return nil
		}
		name := d.Name()
		for _, ext := range exts {
			if strings.HasSuffix(name, ext) {
				found = true
				return filepath.SkipAll
			}
		}
		return nil
	})
	return found
}
