package dart

// `# gazelle:dart_split_limit N`: write a Dart package as several
// `dart_library` modules of at most N files, not one library per directory.
//
// The directive turns the mode on for the package (the directory of a
// `pubspec.yaml`) and below it; `off` or `0` turns it off again. The package's
// own BUILD file then holds every rule of its lib/, bin/ and test/, as with code
// generation (build_runner.go), and a directory below it that has a BUILD file
// of its own is left out. What is written, and why it is correct, is in
// split_graph.go: modules are unions of whole library cycles, in dependency
// order, so the module graph has no cycle. Without the directive nothing
// here runs.
//
// The rules:
//
//	dart_package_metadata  <pkg>_package   the package's name and language version, stated once
//	dart_library           <pkg>_<dir>...  one per module, with `srcs`, `package` and its `deps`
//	dart_library           <pkg>           no sources; depends on every module, for other packages
//	dart_binary, dart_test                 as without the directive, plus deps on the modules they import
//
// All of them carry the tag `dart_split_module`, which says the split wrote the
// rule (split_ownership.go) and is how a later run finds the modules: it keeps
// each library in the module it was in unless that breaks the limit or the
// acyclic module graph, and removes a module that has become empty.

import (
	"log"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/resolve"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

const (
	splitLimitDirective = "dart_split_limit"
	splitTag            = "dart_split_module"
)

// parseSplitLimit reads the directive's value: a number of files, or off.
func parseSplitLimit(value, rel string) int {
	v := strings.TrimSpace(value)
	if v == buildRunnerOff || v == "0" {
		return 0
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < 0 {
		log.Fatalf("dart: %s: # gazelle:%s %q: want the most files of a module (a positive number), or off",
			rootLabel(rel), splitLimitDirective, value)
	}
	return n
}

func splitLimitOf(c *config.Config) int {
	if c.Exts == nil {
		return 0
	}
	n, _ := c.Exts[splitLimitDirective].(int)
	return n
}

// generateSplitPackage handles a directory of a Dart package in split mode. It
// returns false for a directory it leaves to the per-directory rules.
func generateSplitPackage(args language.GenerateArgs) (language.GenerateResult, bool) {
	limit := splitLimitOf(args.Config)
	if limit == 0 {
		return language.GenerateResult{}, false
	}
	root, ok := dartPackageRoot(args.Config.RepoRoot, args.Rel)
	if !ok {
		return language.GenerateResult{}, false
	}
	if args.Rel != root {
		if _, inside := codegenScope(root, args.Rel); !inside || args.File != nil || splitBetween(root, args.Rel) {
			return language.GenerateResult{}, false
		}
		return language.GenerateResult{}, true
	}
	pkgName := libraryName(args.Rel, args.Dir, args.Config)
	files, splitDirs := scanPackage(args)
	for _, d := range sortedKeys(splitDirs) {
		log.Printf("dart: %s: %s has a BUILD file, so the split rules of %s leave its files out. "+
			"Delete that BUILD file to include them.", rootLabel(args.Rel), d, rootLabel(args.Rel))
	}
	return splitRules(args, limit, pkgName, files), true
}

// warnSplitIgnored says why a package with a `dart_split_limit` is written
// whole: its code generation (build_runner.go) takes it first.
func warnSplitIgnored(args language.GenerateArgs) {
	if root, ok := dartPackageRoot(args.Config.RepoRoot, args.Rel); ok && root == args.Rel && splitLimitOf(args.Config) > 0 {
		log.Printf("dart: %s: # gazelle:%s is ignored, because the package has code generation "+
			"(dart_build_runner), which writes its rules as one library. Add `# gazelle:%s off` to split it.",
			rootLabel(args.Rel), splitLimitDirective, buildRunnerDirective)
	}
}

func sortedKeys(m map[string]bool) []string {
	var out []string
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// splitPackage is the libraries of a package's lib/ and the imports between them.
type splitPackage struct {
	pkg     string
	byPath  map[string]scannedFile // every file of lib/, bin/ and test/
	libs    []string               // library files, by directory then path
	members [][]string             // the files of each library: itself, then its parts
	owner   map[string]string      // part file -> its library file
	unitOf  map[string]int         // file of lib/ -> its library's index
	units   []splitUnit
}

// refPath resolves a URI named in a file to a package-relative path, "" when
// it names something outside the package.
func refPath(from, uri, pkgName string) string {
	switch {
	case strings.HasPrefix(uri, "package:"):
		rest := strings.TrimPrefix(uri, "package:")
		if parts := strings.SplitN(rest, "/", 2); len(parts) == 2 && parts[0] == pkgName {
			return path.Join("lib", parts[1])
		}
		return ""
	case strings.Contains(uri, ":"):
		return ""
	}
	return path.Join(path.Dir(from), uri)
}

func newSplitPackage(pkgName string, files []scannedFile) *splitPackage {
	p := &splitPackage{pkg: pkgName, byPath: map[string]scannedFile{}, owner: map[string]string{}, unitOf: map[string]int{}}
	isLib := func(f scannedFile) bool {
		return f.Dart && !f.Split && strings.HasPrefix(f.Path, "lib/")
	}
	lib := map[string]scannedFile{}
	for _, f := range files {
		p.byPath[f.Path] = f
		if isLib(f) {
			lib[f.Path] = f
		}
	}
	for _, f := range files {
		if _, ok := lib[f.Path]; !ok {
			continue
		}
		for _, uri := range f.Parts {
			if t := refPath(f.Path, uri, pkgName); t != f.Path {
				if _, ok := lib[t]; ok {
					p.owner[t] = f.Path
				}
			}
		}
	}
	for _, f := range files {
		if t := refPath(f.Path, f.PartOf, pkgName); f.PartOf != "" && p.owner[f.Path] == "" && t != f.Path {
			if _, ok := lib[t]; ok {
				p.owner[f.Path] = t
			}
		}
	}
	p.breakOwnerCycles()
	for lp := range lib {
		if p.rep(lp) == lp {
			p.libs = append(p.libs, lp)
		}
	}
	p.sortLibs()
	p.addEdges(lib)
	return p
}

// breakOwnerCycles makes each file of a ring of `part` directives a library of its
// own. Dart does not allow such a ring, but a package can have one while
// somebody edits it.
func (p *splitPackage) breakOwnerCycles() {
	walk := map[string]int{} // the walk that reached the file first
	id := 0
	for start := range p.owner {
		id++
		f := start
		for walk[f] == 0 {
			walk[f] = id
			o, ok := p.owner[f]
			if !ok {
				break
			}
			f = o
		}
		if walk[f] != id {
			continue // joins an earlier walk
		}
		// f has no owner, or is on a ring: take the ring apart.
		for o, ok := p.owner[f]; ok; o, ok = p.owner[f] {
			delete(p.owner, f)
			f = o
		}
	}
}

// rep returns the library a file belongs to: itself, or the library whose part
// it is, through the parts of parts. The owners have no cycle
// (breakOwnerCycles).
func (p *splitPackage) rep(f string) string {
	for {
		o, ok := p.owner[f]
		if !ok {
			return f
		}
		f = o
	}
}

func (p *splitPackage) sortLibs() {
	sort.Slice(p.libs, func(i, j int) bool {
		di, dj := path.Dir(p.libs[i]), path.Dir(p.libs[j])
		if di != dj {
			return di < dj
		}
		return p.libs[i] < p.libs[j]
	})
	for i, l := range p.libs {
		p.unitOf[l] = i
	}
}

// addEdges fills members and units: the parts of each library, its directory
// and the libraries it imports or exports (a part's imports count as its
// library's).
func (p *splitPackage) addEdges(lib map[string]scannedFile) {
	p.members = make([][]string, len(p.libs))
	p.units = make([]splitUnit, len(p.libs))
	dirRank := map[string]int{}
	var dirs []string
	for _, l := range p.libs {
		dirs = append(dirs, path.Dir(l))
	}
	for _, d := range dirs {
		if _, ok := dirRank[d]; !ok {
			dirRank[d] = len(dirRank)
		}
	}
	for i, l := range p.libs {
		p.members[i] = []string{l}
		p.units[i].Dir = dirRank[path.Dir(l)]
	}
	var parts []string
	for f := range lib {
		if r := p.rep(f); r != f {
			parts = append(parts, f)
		}
	}
	sort.Strings(parts)
	for _, f := range parts {
		i := p.unitOf[p.rep(f)]
		p.members[i] = append(p.members[i], f)
		p.unitOf[f] = i
	}
	for i, ms := range p.members {
		p.units[i].Files = len(ms)
		for _, f := range ms {
			for _, imp := range lib[f].Imports {
				if t, ok := p.unitOf[refPath(f, imp.URI, p.pkg)]; ok && refPath(f, imp.URI, p.pkg) != "" && t != i {
					p.units[i].Deps = append(p.units[i].Deps, t)
				}
			}
		}
	}
}

// existingModules returns the modules an earlier run wrote: name and files, by
// name. A library without sources that an earlier package name left behind counts
// as an empty one, so it goes.
func existingModules(c *config.Config, f *rule.File, pkgName string) (names []string, srcs map[string][]string) {
	srcs = map[string][]string{}
	if f == nil {
		return nil, srcs
	}
	for _, r := range f.Rules {
		if hasKind(c, r, "dart_library") && splitOwns(r) && r.Name() != pkgName {
			names = append(names, r.Name())
			srcs[r.Name()] = r.AttrStrings("srcs")
		}
	}
	sort.Strings(names)
	return names, srcs
}

// priorOf returns, per library, the id (an index into names) of the module that
// held it.
func (p *splitPackage) priorOf(names []string, srcs map[string][]string) []int {
	prior := make([]int, len(p.libs))
	for i := range prior {
		prior[i] = -1
	}
	for id, n := range names {
		for _, s := range srcs[n] {
			if i, ok := p.unitOf[s]; ok && p.libs[i] == s {
				prior[i] = id
			}
		}
	}
	return prior
}

var slugRe = regexp.MustCompile(`[^A-Za-z0-9_]+`)

// moduleSlug names a module after the directory most of its files are in,
// without the leading `lib/` and `src/`; the deepest directory on a tie.
func (p *splitPackage) moduleSlug(files []string) string {
	count := map[string]int{}
	for _, f := range files {
		count[path.Dir(f)]++
	}
	best, n := "", -1
	for _, d := range sortedKeysInt(count) {
		if count[d] > n || (count[d] == n && len(d) > len(best)) {
			best, n = d, count[d]
		}
	}
	s := strings.TrimPrefix(strings.TrimPrefix(best, "lib"), "/")
	s = strings.TrimPrefix(strings.TrimPrefix(s, "src"), "/")
	if s == "" {
		// Files directly in lib/ (or lib/src/): the first one's name.
		first := ""
		for _, f := range files {
			if path.Dir(f) == best && (first == "" || f < first) {
				first = f
			}
		}
		s = strings.TrimSuffix(path.Base(first), ".dart")
	}
	return slugRe.ReplaceAllString(s, "_")
}

func sortedKeysInt(m map[string]int) []string {
	var out []string
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// pubspecLanguageVersion returns the `<major>.<minor>` of the pubspec's
// `environment: sdk:` lower bound, "" when there is none.
func pubspecLanguageVersion(dir string) string {
	data, err := os.ReadFile(filepath.Join(dir, "pubspec.yaml"))
	if err != nil {
		return ""
	}
	sdk := regexp.MustCompile(`^\s+sdk:\s*['"]?[\^>=\s]*(\d+\.\d+)`)
	inEnv := false
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(line, "environment:") {
			inEnv = true
		} else if line != "" && line[0] != ' ' && line[0] != '\t' {
			inEnv = false
		}
		if m := sdk.FindStringSubmatch(line); inEnv && m != nil {
			return m[1]
		}
	}
	return ""
}

// splitRules writes the rules of a package in split mode.
func splitRules(args language.GenerateArgs, limit int, pkgName string, files []scannedFile) language.GenerateResult {
	if umbrellaBlocked(args.Config, args.File, pkgName) {
		log.Printf("dart: %s: the package is not split and its rules stay as they are: :%s has `srcs` that Gazelle "+
			"cannot take out (a glob or another expression, or `# keep`), so the whole package would compile in it "+
			"next to the modules. Remove its `srcs` and run Gazelle again.", rootLabel(args.Rel), pkgName)
		return language.GenerateResult{}
	}
	p := newSplitPackage(pkgName, files)
	warnSharedSources(args, p)
	names, srcs := existingModules(args.Config, args.File, pkgName)
	plan, err := planModules(p.units, p.priorOf(names, srcs), limit)
	if err != nil {
		log.Fatalf("dart: %s: cannot split package %s: %v", rootLabel(args.Rel), pkgName, err)
	}
	var res language.GenerateResult
	meta, metaRule := p.metadata(args)
	if metaRule != nil {
		res.Gen = append(res.Gen, metaRule)
		res.Imports = append(res.Imports, nil)
	}
	mains, gone := p.mainRules(args)
	modFiles := make([][]string, len(plan.Inherits))
	for i, ms := range p.members {
		modFiles[plan.Module[i]] = append(modFiles[plan.Module[i]], ms...)
	}
	modName := make([]string, len(modFiles))
	kept := map[string]bool{}
	for m, in := range plan.Inherits {
		if in >= 0 {
			modName[m] = names[in]
			kept[names[in]] = true
		}
	}
	// A name is taken by any other rule of the file, and by a module that
	// stays. A module that goes (gone, below) frees its name, so a package
	// cut afresh does not get `_2` names that stick.
	taken := map[string]bool{pkgName: true, strings.TrimPrefix(meta, ":"): true}
	for _, m := range mains {
		taken[m.rule.Name()] = true
	}
	if args.File != nil {
		tagged := map[string]bool{}
		for _, n := range names {
			tagged[n] = !kept[n]
		}
		for _, r := range args.File.Rules {
			if !tagged[r.Name()] {
				taken[r.Name()] = true
			}
		}
	}
	for m := range modName {
		sort.Strings(modFiles[m])
		if modName[m] == "" {
			modName[m] = uniqueName(pkgName+"_"+p.moduleSlug(modFiles[m]), taken)
		}
	}
	modLabel := func(f string) string { return ":" + modName[plan.Module[p.unitOf[f]]] }
	var all []string
	for m := range modFiles {
		sort.Strings(modFiles[m])
		r := rule.NewRule("dart_library", modName[m])
		r.SetAttr("srcs", modFiles[m])
		r.SetAttr("package", meta)
		r.SetAttr("tags", []string{splitTag})
		r.SetAttr("visibility", []string{"//visibility:public"})
		imports := newImportSet(pkgName)
		for _, f := range modFiles[m] {
			imports.add(p.byPath[f])
			imports.local = append(imports.local, p.localDeps(f, modLabel, ":"+modName[m])...)
		}
		imports.local = uniqueSorted(imports.local)
		res.Gen = append(res.Gen, r)
		res.Imports = append(res.Imports, imports)
		all = append(all, ":"+modName[m])
	}
	if old := ruleNamed(args.File, pkgName); old != nil && !hasKind(args.Config, old, "dart_library") {
		log.Printf("dart: %s: the split writes no dart_library :%s, because a %s has that name. Imports of this package "+
			"that Gazelle cannot place in a module do not resolve; rename the %s to get the library.",
			rootLabel(args.Rel), pkgName, old.Kind(), old.Kind())
	} else {
		umbrella := rule.NewRule("dart_library", pkgName)
		umbrella.SetAttr("visibility", []string{"//visibility:public"})
		if old == nil || hasTag(old, splitTag) {
			umbrella.SetAttr("tags", []string{splitTag})
		}
		u := newImportSet(pkgName)
		u.local = all
		res.Gen = append(res.Gen, umbrella)
		res.Imports = append(res.Imports, u)
	}
	for _, m := range mains {
		for _, f := range m.reached {
			m.imports.local = append(m.imports.local, p.localDeps(f, modLabel, "")...)
		}
		m.imports.local = uniqueSorted(m.imports.local)
		res.Gen = append(res.Gen, m.rule)
		res.Imports = append(res.Imports, m.imports)
	}
	used := map[string]bool{}
	for _, n := range modName {
		used[n] = true
	}
	for _, n := range names {
		if !used[n] {
			gone = append(gone, ruleNamed(args.File, n))
		}
	}
	if stale := staleMetadata(args, meta); stale != nil {
		gone = append(gone, stale)
	}
	if args.File != nil {
		goneNames := deleteRules(args, gone)
		written := map[string]bool{}
		for _, r := range res.Gen {
			written[r.Name()] = true
			delete(goneNames, r.Name())
		}
		for _, r := range args.File.Rules {
			if len(goneNames) > 0 && (!written[r.Name()] || r.ShouldKeep()) {
				logDangling(args, r, goneNames)
			}
		}
	}
	insertNew(args.File, res.Gen)
	return res
}

func uniqueName(base string, taken map[string]bool) string {
	name := base
	for i := 2; taken[name]; i++ {
		name = base + "_" + strconv.Itoa(i)
	}
	taken[name] = true
	return name
}

func uniqueSorted(in []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	sort.Strings(out)
	return out
}

// localDeps returns the module labels of the lib/ files that file f of the
// package names by import, export or part, except `self`.
func (p *splitPackage) localDeps(f string, modLabel func(string) string, self string) []string {
	var out []string
	sf := p.byPath[f]
	for _, imp := range sf.Imports {
		t := refPath(f, imp.URI, p.pkg)
		if _, ok := p.unitOf[t]; ok && t != "" {
			if l := modLabel(t); l != self {
				out = append(out, l)
			}
		}
	}
	return out
}

// metadata returns the label rules refer to the package by, and the
// `dart_package_metadata` to write: none when a person declared this package in
// the file, whatever the rule's name. That declaration says what the package's
// language version is, not the pubspec. One that declares another package is not
// about these files.
func (p *splitPackage) metadata(args language.GenerateArgs) (string, *rule.Rule) {
	var own, other *rule.Rule
	if args.File != nil {
		for _, r := range args.File.Rules {
			switch {
			case !hasKind(args.Config, r, "dart_package_metadata"):
			case splitOwns(r):
				own = r
			case r.AttrString("package_name") == p.pkg:
				return ":" + r.Name(), nil
			default:
				other = r
			}
		}
	}
	name := ""
	if own != nil {
		name = own.Name()
	} else {
		name = uniqueName(p.pkg+"_package", ruleNames(args.File))
	}
	if other != nil {
		log.Printf("dart: %s: :%s declares the package %q and this one is %q (pubspec.yaml or `# gazelle:dart_package_name`), "+
			"so the modules use :%s.", rootLabel(args.Rel), other.Name(), other.AttrString("package_name"), p.pkg, name)
	}
	r := rule.NewRule("dart_package_metadata", name)
	r.SetAttr("package_name", p.pkg)
	if v := pubspecLanguageVersion(args.Dir); v != "" {
		r.SetAttr("language_version", v)
	}
	r.SetAttr("tags", []string{splitTag})
	return ":" + name, r
}

type splitMain struct {
	rule    *rule.Rule
	imports *importSet
	reached []string // the main and the files it reaches, for their lib/ imports
}

// mainRules returns the `dart_binary` of each file of bin/ (and of each file of
// tool/ or example/ with a main()) and the `dart_test` of each `_test.dart` of
// test/, as in a package with code generation. The rules
// of the file that have the same main keep their names, and stay a person's when
// they have no tag. stale are the split's rules whose main is gone, or has moved
// behind a BUILD file of its own.
func (p *splitPackage) mainRules(args language.GenerateArgs) (out []splitMain, stale []*rule.Rule) {
	byMain := map[string][]*rule.Rule{}
	taken := map[string]bool{}
	if args.File != nil {
		claimed := claimedOutputs(args.File)
		for _, r := range args.File.Rules {
			if isMainRule(args.Config, r) {
				main := mainPath(r)
				sf, onDisk := p.byPath[main]
				if splitOwns(r) && inMainDirs(main) && !claimed[main] && (!onDisk || sf.Split) {
					stale = append(stale, r)
					continue
				}
				byMain[main] = append(byMain[main], r)
			}
			taken[r.Name()] = true
		}
	}
	var paths []string
	for f, sf := range p.byPath {
		if !sf.Split && sf.Dart && isEntry(sf) {
			paths = append(paths, f)
		}
	}
	sort.Strings(paths)
	for _, f := range paths {
		kind, name, scope := entryRule(f)
		suffix := "_" + strings.TrimSuffix(scope, "/")
		if name == p.pkg {
			name += suffix
		}
		srcs, imports := reach(p.byPath[f], scope, p.pkg, p.byPath, map[string]bool{})
		imports.self = p.pkg
		add := func(name string, own bool) {
			r := rule.NewRule(kind, name)
			r.SetAttr("main", f)
			if own {
				r.SetAttr("tags", []string{splitTag})
			}
			if len(srcs) > 0 {
				r.SetAttr("srcs", srcs)
			}
			is := *imports
			out = append(out, splitMain{rule: r, imports: &is, reached: append([]string{f}, srcs...)})
		}
		found := false
		for _, r := range byMain[f] {
			if hasKind(args.Config, r, kind) {
				add(r.Name(), hasTag(r, splitTag))
				found = true
			}
		}
		if found {
			continue
		}
		if taken[name] {
			// The rule of that name may be a person's own for this file, of a
			// kind Gazelle does not know. Otherwise the name is just taken.
			if r := ruleNamed(args.File, name); r != nil && localRefs(args, r)[f] {
				continue
			}
			name = uniqueName(name+suffix, taken)
		}
		taken[name] = true
		add(name, true)
	}
	return out, stale
}

// moduleSpecs indexes the libraries of a split module: `<pkg>/<path under
// lib/>` is the import spec of each file, so a `package:` import in another
// package resolves to the module that owns the file. The package name is the
// one the module's `dart_package_metadata` states.
func moduleSpecs(c *config.Config, r *rule.Rule, f *rule.File) []resolve.ImportSpec {
	if f == nil || !isModule(c, r) {
		return nil
	}
	label := r.AttrString("package")
	pkg := ""
	for _, m := range f.Rules {
		if hasKind(c, m, "dart_package_metadata") && ":"+m.Name() == label {
			pkg = m.AttrString("package_name")
		}
	}
	if pkg == "" {
		return nil
	}
	var specs []resolve.ImportSpec
	for _, s := range r.AttrStrings("srcs") {
		if strings.HasPrefix(s, "lib/") {
			specs = append(specs, resolve.ImportSpec{Lang: dartName, Imp: pkg + "/" + strings.TrimPrefix(s, "lib/")})
		}
	}
	return specs
}

func hasTag(r *rule.Rule, tag string) bool {
	for _, t := range r.AttrStrings("tags") {
		if t == tag {
			return true
		}
	}
	return false
}

// resolveModules returns the labels of the modules that own the libraries of
// pkg that paths name, and whether some path has no module (the package is
// not split, or the file is not in a module).
func resolveModules(c *config.Config, ix *resolve.RuleIndex, pkg string, paths map[string]bool, from label.Label) ([]string, bool) {
	return resolveModulesInPkg(c, ix, pkg, paths, from, "")
}

func resolveModulesInPkg(c *config.Config, ix *resolve.RuleIndex, pkg string, paths map[string]bool, from label.Label, targetPkg string) ([]string, bool) {
	var out []string
	missing := false
	for _, p := range sortedKeys(paths) {
		found := false
		spec := resolve.ImportSpec{Lang: dartName, Imp: pkg + "/" + p}
		for _, m := range ix.FindRulesByImportWithConfig(c, spec, dartName) {
			if m.IsSelfImport(from) {
				continue
			}
			if targetPkg != "" && m.Label.Pkg != targetPkg {
				continue
			}
			out = append(out, m.Label.Rel(from.Repo, from.Pkg).String())
			found = true
			break
		}
		missing = missing || !found
	}
	return uniqueSorted(out), missing
}
