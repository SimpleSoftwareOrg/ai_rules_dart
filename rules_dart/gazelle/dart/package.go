package dart

// The rules of a Dart package without code generation, and what Gazelle refuses
// about a package's layout.
//
// A Dart package (the directory of a pubspec.yaml) gets all its rules in the
// BUILD file beside pubspec.yaml, as with code generation (build_runner.go):
// one dart_library for all of lib/, a binary or test per entry point (isEntry).
// A dart_library of a directory below lib/ cannot be reached by a `package:`
// URI, and a file outside lib/ is never a library.
//
// Two things stop the run before it writes a file (DoneGeneratingRules): BUILD
// files with Dart rules below a package, mostly left from the per-directory
// layout of rules_dart before 1.0, and two entry points whose rules would get
// the same name.

import (
	"fmt"
	"log"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
	"github.com/bazelbuild/bazel-gazelle/walk"
)

// generateWholePackage writes the rules of a Dart package without code
// generation. It returns false for a directory with no pubspec.yaml at or
// above it, and where `# gazelle:dart_per_directory` applies: those get the
// per-directory rules.
func (d *dartLang) generateWholePackage(args language.GenerateArgs) (language.GenerateResult, bool) {
	if perDirectory(args.Config) {
		return language.GenerateResult{}, false
	}
	root, ok := dartPackageRoot(args.Config.RepoRoot, args.Rel)
	if !ok {
		return language.GenerateResult{}, false
	}
	if args.Rel != root {
		// The package's BUILD file holds the rules of this directory's
		// files, or they get none (web/, and directories Dart has no
		// convention for). A BUILD file here with Dart rules stops the run,
		// unless the split writes the package: it names such files itself.
		if args.File != nil && splitLimitOf(args.Config) == 0 && hasDartRules(args.Config, args.File) {
			d.noteOldBuild(root, path.Join(args.Rel, filepath.Base(args.File.Path)))
		}
		return language.GenerateResult{}, true
	}
	return d.packageRules(args, root, nil), true
}

// perDirectory reports whether `# gazelle:dart_per_directory` applies.
func perDirectory(c *config.Config) bool {
	if c.Exts == nil {
		return false
	}
	on, _ := c.Exts[perDirectoryDirective].(bool)
	return on
}

// packageRules writes, in the directory of a Dart package, the rules of the
// files of its lib/, bin/, test/, tool/ and example/: one dart_library for
// lib/, a dart_binary or dart_test per entry point (isEntry), and with code
// generation (cg not nil) the dart_build_runner.
func (d *dartLang) packageRules(args language.GenerateArgs, root string, cg *codegen) language.GenerateResult {
	pkgName := libraryName(args.Rel, args.Dir, args.Config)
	files, splitDirs := scanPackage(args)
	d.checkSplitDirs(args, root, files, splitDirs)
	res := d.codegenRules(args, cg, pkgName, files, splitDirs)
	d.checkNames(args.Rel, res.Gen)
	return res
}

// checkSplitDirs looks at the directories of the package's lib/, bin/, test/,
// web/, tool/ and example/ that have a BUILD file of their own. One with Dart
// rules stops the run (noteOldBuild); one without, whose Dart files the
// package's rules then leave out, is named.
func (d *dartLang) checkSplitDirs(args language.GenerateArgs, root string, files []scannedFile, splitDirs map[string]bool) {
	if perDirectory(args.Config) {
		return
	}
	hasDart := map[string]bool{}
	for _, f := range files {
		if !f.Split || !f.Dart || strings.HasPrefix(f.Path, "web/") {
			continue
		}
		for dir := path.Dir(f.Path); dir != "." && dir != ""; dir = path.Dir(dir) {
			hasDart[dir] = true
		}
	}
	var leftOut []string
	for _, dir := range sortedKeys(splitDirs) {
		rel := path.Join(args.Rel, dir)
		info, err := walk.GetDirInfo(rel)
		if err != nil || info.File == nil {
			continue
		}
		file := path.Join(rel, filepath.Base(info.File.Path))
		switch {
		case hasDartRules(args.Config, info.File):
			d.noteOldBuild(root, file)
		case hasDart[dir]:
			leftOut = append(leftOut, file)
		}
	}
	if len(leftOut) > 0 {
		log.Printf("dart: %s: the rules of the Dart package leave out the Dart files below these BUILD files, "+
			"which make Bazel packages of their own: %s. Delete them to include the files.",
			rootLabel(args.Rel), strings.Join(leftOut, ", "))
	}
}

// hasDartRules reports whether a BUILD file has a dart_library,
// flutter_library, dart_binary, dart_test or flutter_test without `# keep`.
func hasDartRules(c *config.Config, f *rule.File) bool {
	for _, r := range f.Rules {
		if r.ShouldKeep() {
			continue
		}
		for _, kind := range []string{"dart_library", "flutter_library", "flutter_application", "flutter_plugin", "dart_binary", "dart_test", "flutter_test"} {
			if hasKind(c, r, kind) {
				return true
			}
		}
	}
	return false
}

// noteOldBuild records a BUILD file with Dart rules below the package at root.
func (d *dartLang) noteOldBuild(root, file string) {
	if d.oldBuilds == nil {
		d.oldBuilds = map[string]map[string]bool{}
	}
	if d.oldBuilds[root] == nil {
		d.oldBuilds[root] = map[string]bool{}
	}
	d.oldBuilds[root][file] = true
}

// checkNames records two binaries or tests whose names Bazel refuses in one
// BUILD file: the same name, or one name a directory of the other
// (`sub` and `sub/c_test`).
func (d *dartLang) checkNames(rel string, gen []*rule.Rule) {
	mains := map[string]string{} // name -> main
	var names []string
	for _, r := range gen {
		main := r.AttrString("main")
		if main == "" {
			continue
		}
		if other, ok := mains[r.Name()]; ok {
			d.fatal = append(d.fatal, fmt.Sprintf("dart: %s: %s and %s both get the rule name %s. Rename one of the files.",
				rootLabel(rel), other, main, r.Name()))
			continue
		}
		mains[r.Name()] = main
		names = append(names, r.Name())
	}
	sort.Strings(names)
	for i, a := range names {
		for _, b := range names[i+1:] {
			if strings.HasPrefix(b, a+"/") {
				d.fatal = append(d.fatal, fmt.Sprintf("dart: %s: the rule %s of %s and the rule %s of %s cannot be in one BUILD "+
					"file: Bazel refuses a target name that is a directory of another. Rename one of the files.",
					rootLabel(rel), a, mains[a], b, mains[b]))
			}
		}
	}
}

// DoneGeneratingRules stops the run before Gazelle writes a file when a
// package's layout needs a person (noteOldBuild, checkNames).
func (d *dartLang) DoneGeneratingRules() {
	roots := make([]string, 0, len(d.oldBuilds))
	for root := range d.oldBuilds {
		roots = append(roots, root)
	}
	sort.Strings(roots)
	for _, root := range roots {
		files := sortedKeys(d.oldBuilds[root])
		log.Printf("dart: %s: Gazelle writes the rules of a Dart package in the BUILD file beside its pubspec.yaml, "+
			"but these BUILD files below it have Dart rules, mostly left from the per-directory layout of rules_dart "+
			"before 1.0: %s. Either delete them (from the repository root: rm %s) and run Gazelle again, or keep "+
			"the per-directory layout with `# gazelle:%s` in the BUILD file of %s.",
			rootLabel(root), strings.Join(files, ", "), strings.Join(files, " "), perDirectoryDirective, rootLabel(root))
	}
	for _, f := range d.fatal {
		log.Print(f)
	}
	if len(roots) > 0 || len(d.fatal) > 0 {
		log.Print("dart: Gazelle wrote no file.")
		os.Exit(1)
	}
}
