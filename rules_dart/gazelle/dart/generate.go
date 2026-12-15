package dart

import (
	"log"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

// GenerateRules generates Dart BUILD rules for a directory: the Dart targets,
// then the analysis options targets (analysis_options.go).
func (d *dartLang) GenerateRules(args language.GenerateArgs) language.GenerateResult {
	res := d.generateDartRules(args)
	taken := map[string]bool{}
	for _, r := range res.Gen {
		taken[r.Name()] = true
	}
	gen, imports, empty := d.analysisRules(args, taken)
	res.Gen = append(res.Gen, gen...)
	res.Imports = append(res.Imports, imports...)
	res.Empty = append(res.Empty, empty...)
	return res
}

func (d *dartLang) generateDartRules(args language.GenerateArgs) language.GenerateResult {
	if res, ok := d.generateCodegenPackage(args); ok {
		warnSplitIgnored(args)
		return withRules(res, retireSplit(args, retireToCodegen, res.Gen))
	}
	if res, ok := generateSplitPackage(args); ok {
		return res
	}
	if res, ok := generateWholePackage(args); ok {
		return withRules(res, retireSplit(args, retireToPackage, res.Gen))
	}
	retired := retireSplit(args, retireToDirectories, nil)
	return withRules(generateDirectoryRules(args), retired)
}

// generateWholePackage writes the rules of a Dart package without code
// generation as generateCodegenPackage does with it: all of them in the BUILD
// file beside its pubspec.yaml, none in the directories below. A Dart package
// is the unit of `package:` URIs: a dart_library of a directory below lib/
// cannot be reached by one, and a file outside lib/ is never a library.
//
// It returns false for a directory with no pubspec.yaml at or above it, and
// where `# gazelle:dart_per_directory` applies: those get the per-directory
// rules.
func generateWholePackage(args language.GenerateArgs) (language.GenerateResult, bool) {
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
		// convention for). A BUILD file here is left as it is; the
		// package's directory names it (warnSplitDirs).
		return language.GenerateResult{}, true
	}
	return packageRules(args, nil), true
}

// perDirectory reports whether `# gazelle:dart_per_directory` applies.
func perDirectory(c *config.Config) bool {
	if c.Exts == nil {
		return false
	}
	on, _ := c.Exts[perDirectoryDirective].(bool)
	return on
}

// withRules adds the rules of b to a.
func withRules(a, b language.GenerateResult) language.GenerateResult {
	a.Gen = append(a.Gen, b.Gen...)
	a.Imports = append(a.Imports, b.Imports...)
	return a
}

// generateDirectoryRules generates the rules of one directory's own files.
func generateDirectoryRules(args language.GenerateArgs) language.GenerateResult {
	dartFiles, err := ParseDartDir(args.Dir, args.RegularFiles)
	if err != nil || len(dartFiles) == 0 {
		return language.GenerateResult{}
	}

	warnOnPackageNameOverlap(args)

	// Classify files by conventional directory, relative to the Dart
	// package's root when there is one.
	sub := args.Rel
	if root, ok := dartPackageRoot(args.Config.RepoRoot, args.Rel); ok && root != "" {
		sub = strings.TrimPrefix(strings.TrimPrefix(args.Rel, root), "/")
	}
	var libFiles, binFiles, testFiles []DartFileInfo
	for _, f := range dartFiles {
		switch {
		case isInDir(sub, "test") || strings.HasSuffix(f.Path, "_test.dart"):
			testFiles = append(testFiles, f)
		case isInDir(sub, "bin"):
			binFiles = append(binFiles, f)
		default:
			libFiles = append(libFiles, f)
		}
	}

	var gen []*rule.Rule
	var imports []interface{}

	if len(libFiles) > 0 {
		r := rule.NewRule("dart_library", libraryName(args.Rel, args.Dir, args.Config))
		srcs := fileNames(libFiles)
		sort.Strings(srcs)
		r.SetAttr("srcs", srcs)
		r.SetAttr("visibility", []string{"//visibility:public"})
		needsPkgName := false
		if args.Config.Exts != nil {
			if _, ok := args.Config.Exts["dart_package_name"].(string); ok {
				needsPkgName = true
			}
		}
		if FindPubspecName(args.Dir, args.Rel) != "" {
			needsPkgName = true
		}
		if needsPkgName {
			r.SetAttr("package_name", r.Name())
		}
		gen = append(gen, r)
		imports = append(imports, collectImports(libFiles))
	}

	for _, f := range binFiles {
		name := strings.TrimSuffix(f.Path, ".dart")
		r := rule.NewRule("dart_binary", name)
		r.SetAttr("main", f.Path)
		gen = append(gen, r)
		imports = append(imports, collectImports([]DartFileInfo{f}))
	}

	for _, f := range testFiles {
		name := strings.TrimSuffix(f.Path, ".dart")
		r := rule.NewRule("dart_test", name)
		r.SetAttr("main", f.Path)
		gen = append(gen, r)
		imports = append(imports, collectImports([]DartFileInfo{f}))
	}

	return language.GenerateResult{
		Gen:     gen,
		Imports: imports,
	}
}

// packageDeclLabel returns the in-package reference to a hand-written
// `dart_package_metadata` and the package name it declares, or "" when the
// directory has none.
func packageDeclLabel(args language.GenerateArgs) (label string, declaredName string) {
	if args.File == nil {
		return "", ""
	}
	for _, r := range args.File.Rules {
		if r.Kind() == "dart_package_metadata" {
			return ":" + r.Name(), r.AttrString("package_name")
		}
	}
	return "", ""
}

// warnOnPackageNameOverlap reports a `dart_package_metadata` whose declared name differs
// from the one a pubspec or `# gazelle:dart_package_name` directive supplies.
//
// The declaration wins, which leaves the other a value the developer stated and
// nothing acts on — the exact failure `dart_package_metadata` exists to remove, so it is
// not one to reintroduce silently here. Reported once per directory rather than
// once per emitted rule: it is a property of the directory, and four copies of
// one warning trains people to skip all of them.
func warnOnPackageNameOverlap(args language.GenerateArgs) {
	decl, declaredName := packageDeclLabel(args)
	if decl == "" || declaredName == "" {
		return
	}
	derived := libraryName(args.Rel, args.Dir, args.Config)
	if derived == "" || derived == declaredName {
		return
	}
	log.Printf(
		"dart: %s: dart_package_metadata %q declares package_name %q, but this "+
			"directory otherwise resolves to %q. The declaration wins; drop "+
			"the conflicting pubspec name or `# gazelle:dart_package_name` "+
			"directive.",
		args.Rel, decl, declaredName, derived,
	)
}

// libraryName determines the dart_library target name.
func libraryName(rel string, dir string, c *config.Config) string {
	if c.Exts != nil {
		if name, ok := c.Exts["dart_package_name"].(string); ok && name != "" {
			return name
		}
	}
	if name := FindPubspecName(dir, rel); name != "" {
		return name
	}
	if rel == "" {
		return "lib"
	}
	return path.Base(rel)
}

func isInDir(rel string, dir string) bool {
	return rel == dir || strings.HasPrefix(rel, dir+"/")
}

func fileNames(files []DartFileInfo) []string {
	names := make([]string, len(files))
	for i, f := range files {
		names[i] = f.Path
	}
	return names
}

type importSet struct {
	packages map[string]bool
	// self is the Dart package the rule belongs to and does not depend on
	// (its library, or its dart_build_runner); "" for a rule that may.
	self string
	// paths holds, per package, the paths its `package:` imports name
	// (`package:foo/src/a.dart` -> foo: src/a.dart): the resolver sends an
	// import of a split package to the module that owns the library.
	paths map[string]map[string]bool
	// local holds labels of the package's own modules that the rule depends
	// on (split mode, split.go); they are added to the resolved deps as is.
	local []string
}

func newImportSet(self string) *importSet {
	return &importSet{packages: make(map[string]bool), paths: make(map[string]map[string]bool), self: self}
}

func (is *importSet) add(f scannedFile) {
	for _, imp := range f.Imports {
		is.note(imp)
	}
}

// note records a `package:` import.
func (is *importSet) note(imp DartImport) {
	if !imp.IsPackage {
		return
	}
	is.packages[imp.Package] = true
	if imp.Path == "" {
		return
	}
	if is.paths[imp.Package] == nil {
		is.paths[imp.Package] = make(map[string]bool)
	}
	is.paths[imp.Package][imp.Path] = true
}

func collectImports(files []DartFileInfo) *importSet {
	is := newImportSet("")
	for _, f := range files {
		for _, imp := range f.Imports {
			is.note(imp)
		}
	}
	return is
}

func (is *importSet) SortedPackages() []string {
	var pkgs []string
	for p := range is.packages {
		pkgs = append(pkgs, p)
	}
	sort.Strings(pkgs)
	return pkgs
}

func HasDartFiles(files []string) bool {
	for _, f := range files {
		if filepath.Ext(f) == ".dart" {
			return true
		}
	}
	return false
}
