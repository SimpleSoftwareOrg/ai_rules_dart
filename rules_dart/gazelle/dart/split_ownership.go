package dart

// Whose rule is it? In a package that `# gazelle:dart_split_limit` splits, the
// rules of the split and the rules of a person share one BUILD file. One test
// tells them apart, splitOwns: the rule has the tag `dart_split_module` and no
// `# keep` above it.
//
//   - Every rule the split creates has the tag: the modules, the package's
//     library without sources, its dart_package_metadata, the binaries and the
//     tests.
//   - The split never adds the tag to a rule that is already in the file
//     without it. Such a binary, test or `<pkg>` library gets its `srcs` and
//     `deps` from Gazelle, as always, and stays a person's.
//   - Only owned rules are replaced, merged into each other or deleted.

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
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

// splitOwns reports whether the split wrote r and may change or delete it.
func splitOwns(r *rule.Rule) bool {
	return hasTag(r, splitTag) && !r.ShouldKeep()
}

// hasKind reports whether r is a rule of one of this extension's kinds, under
// whatever name the BUILD file has for it: `# gazelle:map_kind` replaces the
// kind of every rule in the file, and `# gazelle:alias_kind` names a macro that
// wraps a kind. It says yes to the rules Gazelle merges a generated rule of kind
// into, so an alias of a mapped kind has to name the mapped one.
func hasKind(c *config.Config, r *rule.Rule, kind string) bool {
	have := r.Kind()
	if have == kind || c == nil {
		return have == kind
	}
	// A mapped kind may be mapped again; Gazelle refuses a loop later.
	for range len(c.KindMap) {
		m, ok := c.KindMap[kind]
		if !ok {
			break
		}
		kind = m.KindName
	}
	return have == kind || c.AliasMap[have] == kind
}

// isMainRule reports whether r is a dart_binary or a dart_test.
func isMainRule(c *config.Config, r *rule.Rule) bool {
	return hasKind(c, r, "dart_binary") || hasKind(c, r, "dart_test")
}

// isModule reports whether r is a module of the split: an owned library that
// points at the package's metadata (the library without sources does not).
func isModule(c *config.Config, r *rule.Rule) bool {
	return hasKind(c, r, "dart_library") && splitOwns(r) && r.Attr("package") != nil
}

// splitAttrs are the attributes the split writes, per kind.
var splitAttrs = map[string]map[string]bool{
	"dart_library":          {"name": true, "srcs": true, "package": true, "deps": true, "tags": true, "visibility": true},
	"dart_package_metadata": {"name": true, "package_name": true, "language_version": true, "tags": true},
	"dart_binary":           {"name": true, "main": true, "srcs": true, "deps": true, "tags": true},
	"dart_test":             {"name": true, "main": true, "srcs": true, "deps": true, "tags": true},
}

// handEdits returns the attributes a person added to or changed on an owned rule.
func handEdits(c *config.Config, r *rule.Rule) []string {
	writes := map[string]bool{}
	for kind, attrs := range splitAttrs {
		if hasKind(c, r, kind) {
			for k := range attrs {
				writes[k] = true
			}
		}
	}
	var out []string
	for _, k := range r.AttrKeys() {
		v := r.AttrStrings(k)
		switch {
		case !writes[k], hasKeep(r, k),
			k == "tags" && len(v) != 1,
			k == "visibility" && (len(v) != 1 || v[0] != "//visibility:public"):
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}

// hasKeep reports whether attribute k, or a value in its list, has a `# keep`.
func hasKeep(r *rule.Rule, k string) bool {
	// Merging a list with nothing leaves the values marked `# keep`.
	if rule.MergeList(nil, r.Attr(k)) != nil {
		return true
	}
	c := r.AttrComments(k)
	if c == nil {
		return false
	}
	for _, t := range append(append(c.Before[:0:0], c.Before...), c.Suffix...) {
		if w := strings.Fields(strings.TrimLeft(t.Token, "#")); len(w) > 0 && strings.TrimSuffix(w[0], ":") == "keep" {
			return true
		}
	}
	return false
}

// logLostEdits names what a person had set on owned rules that are deleted.
func logLostEdits(args language.GenerateArgs, gone []*rule.Rule) {
	for _, r := range gone {
		if e := handEdits(args.Config, r); len(e) > 0 {
			log.Printf("dart: %s: :%s is removed, and with it what was set on it by hand: %s.",
				rootLabel(args.Rel), r.Name(), strings.Join(e, ", "))
		}
	}
}

func ruleNamed(f *rule.File, name string) *rule.Rule {
	if f == nil {
		return nil
	}
	for _, r := range f.Rules {
		if r.Name() == name {
			return r
		}
	}
	return nil
}

// ruleNames returns the names the BUILD file uses.
func ruleNames(f *rule.File) map[string]bool {
	names := map[string]bool{}
	if f != nil {
		for _, r := range f.Rules {
			names[r.Name()] = true
		}
	}
	return names
}

// umbrellaBlocked reports whether the BUILD file has a library with the
// package's name whose sources Gazelle cannot take out of it. The split
// cannot write its library without sources then.
func umbrellaBlocked(c *config.Config, f *rule.File, pkgName string) bool {
	r := ruleNamed(f, pkgName)
	return r != nil && hasKind(c, r, "dart_library") && r.Attr("srcs") != nil &&
		(r.AttrStrings("srcs") == nil || r.ShouldKeep() || hasKeep(r, "srcs"))
}

// warnSharedSources names the libraries of a person that list files the modules
// have too. They stay as they are, and nothing the split writes uses them.
func warnSharedSources(args language.GenerateArgs, p *splitPackage) {
	if args.File == nil {
		return
	}
	for _, r := range args.File.Rules {
		if !hasKind(args.Config, r, "dart_library") || splitOwns(r) || r.Name() == p.pkg {
			continue
		}
		var shared []string
		for _, s := range r.AttrStrings("srcs") {
			if _, ok := p.unitOf[strings.TrimPrefix(s, ":")]; ok {
				shared = append(shared, s)
			}
		}
		if g, ok := rule.ParseGlobExpr(r.Attr("srcs")); ok {
			for _, s := range g.Patterns {
				if strings.HasPrefix(s, "lib/") || strings.HasPrefix(s, "**") {
					shared = append(shared, s)
				}
			}
		}
		if len(shared) > 0 {
			log.Printf("dart: %s: :%s is not the split's, so it stays as it is, but the modules have its files too (%s): "+
				"they compile twice. Remove it if the modules replace it.",
				rootLabel(args.Rel), r.Name(), listSome(shared))
		}
	}
}

func listSome(s []string) string {
	if len(s) > 3 {
		return strings.Join(s[:3], ", ") + " and " + strconv.Itoa(len(s)-3) + " more"
	}
	return strings.Join(s, ", ")
}

// deleteRules takes owned rules out of the file and returns their names. What a
// person had set on them is logged.
func deleteRules(args language.GenerateArgs, gone []*rule.Rule) map[string]bool {
	logLostEdits(args, gone)
	names := map[string]bool{}
	for _, r := range gone {
		names[r.Name()] = true
		r.Delete()
	}
	if len(gone) > 0 {
		args.File.Sync() // takes them out of File.Rules
	}
	return names
}

// insertNew puts the split's rules that the BUILD file does not have into it.
// Gazelle would do so too, but it first looks for a library with the same `srcs`
// and would merge a module into a person's library, under that library's name.
func insertNew(f *rule.File, gen []*rule.Rule) {
	if f == nil {
		return
	}
	names := ruleNames(f)
	for _, r := range gen {
		if !names[r.Name()] {
			r.Insert(f)
		}
	}
}

var quotedRe = regexp.MustCompile(`"([^"\n]*)"|'([^'\n]*)'`)

// bareLabelAttrs are the attributes in which a string without `:` or `//` is a
// target or a file. In any other (`package_name`, `args`) it is just a string.
var bareLabelAttrs = map[string]bool{
	"actual": true, "data": true, "deps": true, "exports": true, "main": true, "package": true, "srcs": true, "tests": true,
}

// localRefs returns the targets and files of its own package that a rule of the
// file names, without the leading colon. It reads the strings in the file's
// text, so it also finds those in a `select` or a `glob`.
func localRefs(args language.GenerateArgs, r *rule.Rule) map[string]bool {
	refs := map[string]bool{}
	for _, k := range r.AttrKeys() {
		if k == "name" || k == "tags" {
			continue
		}
		start, end := r.Attr(k).Span()
		if start.Byte >= end.Byte || end.Byte > len(args.File.Content) {
			continue
		}
		for _, m := range quotedRe.FindAllSubmatch(args.File.Content[start.Byte:end.Byte], -1) {
			s := strings.TrimPrefix(string(m[1])+string(m[2]), "@")
			own := "//" + args.Rel
			switch {
			case strings.HasPrefix(s, ":"):
				refs[s[1:]] = true
			case strings.HasPrefix(s, own+":"):
				refs[s[len(own)+1:]] = true
			case s == own && args.Rel != "":
				refs[path.Base(args.Rel)] = true
			case bareLabelAttrs[k] && !strings.Contains(s, "//"):
				refs[s] = true
			}
		}
	}
	return refs
}

// staleMetadata returns the metadata the split wrote before a person declared the
// package in the same file, when no rule of a person names it.
func staleMetadata(args language.GenerateArgs, current string) *rule.Rule {
	if args.File == nil {
		return nil
	}
	var stale *rule.Rule
	for _, r := range args.File.Rules {
		if hasKind(args.Config, r, "dart_package_metadata") && splitOwns(r) && ":"+r.Name() != current {
			stale = r
		}
	}
	if stale == nil {
		return nil
	}
	for _, r := range args.File.Rules {
		if !splitOwns(r) && localRefs(args, r)[stale.Name()] {
			return nil
		}
	}
	return stale
}

// logDangling names the rules Gazelle does not write that refer to a rule that is
// gone.
func logDangling(args language.GenerateArgs, r *rule.Rule, gone map[string]bool) {
	var dangling []string
	for _, s := range sortedKeys(localRefs(args, r)) {
		if gone[s] {
			dangling = append(dangling, ":"+s)
		}
	}
	if len(dangling) > 0 {
		log.Printf("dart: %s: :%s is not the split's, so it stays as it is, but it names %s, which no longer exists. Correct it by hand.",
			rootLabel(args.Rel), r.Name(), listSome(dangling))
	}
}

// retireTo is what writes the rules of a package whose split rules go.
type retireTo int

const (
	// The per-directory rules (no package, or `dart_per_directory`).
	retireToDirectories retireTo = iota
	// The package's rules with code generation (generateCodegenPackage).
	retireToCodegen
	// The package's rules without it (generateWholePackage).
	retireToPackage
)

// retireSplit takes the split's rules out of a BUILD file that it no longer
// writes: the split is off, and the per-directory rules replace them, or the
// package's one BUILD file (by retireToCodegen or retireToPackage) puts the
// rules of replaced in the same file.
//
// Owned rules go, with two exceptions that only lose the tag, so they are a
// person's from then on: one that a rule of replaced merges into, and a binary
// or test on which a person set an attribute. The metadata stays while a rule
// that stays names it. The result holds the rules whose `deps` Gazelle has kept
// on the modules, to be resolved again; what Gazelle cannot correct is logged.
func retireSplit(args language.GenerateArgs, by retireTo, replaced []*rule.Rule) language.GenerateResult {
	var res language.GenerateResult
	f := args.File
	if f == nil {
		return res
	}
	owned := false
	for _, r := range f.Rules {
		owned = owned || splitOwns(r)
	}
	if !owned {
		return res
	}
	pkgName := libraryName(args.Rel, args.Dir, args.Config)
	merged := map[*rule.Rule]bool{}
	for _, g := range replaced {
		if r := mergeTarget(args.Config, f, g); r != nil {
			merged[r] = true
		}
	}
	claimed := claimedOutputs(f)
	mainGone := func(r *rule.Rule) bool {
		main := mainPath(r)
		if !inMainDirs(main) || claimed[main] {
			return false
		}
		_, err := os.Stat(filepath.Join(args.Dir, filepath.FromSlash(main)))
		return err != nil
	}

	var gone, stay, metas []*rule.Rule
	modules, mains, umbrella := 0, 0, false
	for _, r := range f.Rules {
		switch {
		case !splitOwns(r):
			stay = append(stay, r)
		case hasKind(args.Config, r, "dart_package_metadata"):
			metas = append(metas, r)
		case merged[r] && !isModule(args.Config, r),
			isMainRule(args.Config, r) && len(handEdits(args.Config, r)) > 0 && !mainGone(r):
			removeTag(r, splitTag)
			stay = append(stay, r)
		default:
			gone = append(gone, r)
			switch {
			case isMainRule(args.Config, r):
				mains++
			case r.Name() == pkgName:
				umbrella = true
			default:
				modules++
			}
		}
	}
	var what []string
	if modules > 0 {
		what = append(what, "the "+strconv.Itoa(modules)+" split modules")
	}
	if mains > 0 {
		what = append(what, "their binaries and tests")
	}
	if umbrella {
		what = append(what, "the "+pkgName+" target")
	}
	for _, m := range metas {
		used := false
		for _, r := range stay {
			used = used || localRefs(args, r)[m.Name()]
		}
		if !used {
			gone = append(gone, m)
			what = append(what, m.Name())
		}
	}
	if len(gone) == 0 {
		return res
	}
	switch {
	case by == retireToCodegen:
		log.Printf("dart: %s: the package has code generation, so %s are removed; its one library replaces them.",
			rootLabel(args.Rel), joinAnd(what))
	case by == retireToPackage:
		log.Printf("dart: %s: %s is off, so %s are removed; the package's one library replaces them.",
			rootLabel(args.Rel), splitLimitDirective, joinAnd(what))
	case splitLimitOf(args.Config) == 0:
		log.Printf("dart: %s: %s is off, so %s are removed; the per-directory rules replace them.",
			rootLabel(args.Rel), splitLimitDirective, joinAnd(what))
	default:
		log.Printf("dart: %s: this is not the directory of a split package any more, so %s are removed.",
			rootLabel(args.Rel), joinAnd(what))
	}
	goneNames := deleteRules(args, gone)
	var moved []string // rules that stay, with files of lib/, bin/ or test/
	for _, r := range stay {
		if merged[r] {
			continue
		}
		names, filesMoved := false, false
		for s := range localRefs(args, r) {
			names = names || goneNames[s]
			if _, inside := codegenScope("", s); inside && strings.Contains(s, "/") {
				filesMoved = true
			}
		}
		if filesMoved {
			moved = append(moved, ":"+r.Name())
		}
		if !names {
			continue
		}
		g, imports := refreshDeps(args, pkgName, r)
		if g == nil {
			logDangling(args, r, goneNames)
			continue
		}
		res.Gen = append(res.Gen, g)
		res.Imports = append(res.Imports, imports)
		if g.Kind() == "dart_library" {
			log.Printf("dart: %s: :%s is not the split's, so it stays, but it has no sources and no modules to "+
				"depend on any more. Remove it, or write its `deps`.", rootLabel(args.Rel), r.Name())
		}
	}
	if by == retireToDirectories && len(moved) > 0 {
		log.Printf("dart: %s: rules that are not the split's stay, but their files are in directories that have "+
			"BUILD files of their own now: %s. Move the rules there.", rootLabel(args.Rel), strings.Join(moved, ", "))
	}
	return res
}

// mergeTarget returns the rule of the file that Gazelle will merge g into: the
// one with its name, else the only one with its main.
func mergeTarget(c *config.Config, f *rule.File, g *rule.Rule) *rule.Rule {
	if r := ruleNamed(f, g.Name()); r != nil {
		if hasKind(c, r, g.Kind()) {
			return r
		}
		return nil
	}
	var same *rule.Rule
	for _, r := range f.Rules {
		if g.AttrString("main") != "" && r.AttrString("main") == g.AttrString("main") && hasKind(c, r, g.Kind()) {
			if same != nil {
				return nil
			}
			same = r
		}
	}
	return same
}

// mainPath returns the file a binary or test starts from.
func mainPath(r *rule.Rule) string { return strings.TrimPrefix(r.AttrString("main"), ":") }

// inMainDirs reports whether a file is in bin/, test/, tool/ or example/, whose
// binaries and tests the split writes.
func inMainDirs(f string) bool {
	return strings.HasPrefix(f, "bin/") || strings.HasPrefix(f, "test/") || inProgramDirs(f)
}

// refreshDeps returns a rule to merge into r so that Gazelle resolves its
// `deps` again, for a rule of a person whose `deps` the split kept up to date: the
// binary or test of a file of bin/ or test/, and the package's library without
// sources (which then has none). It returns nil for any other.
func refreshDeps(args language.GenerateArgs, pkgName string, r *rule.Rule) (*rule.Rule, *importSet) {
	main := mainPath(r)
	kind := ""
	switch {
	case r.ShouldKeep() || r.Attr("srcs") != nil && r.AttrStrings("srcs") == nil:
	case isMain(main) && strings.HasPrefix(main, "test/") && hasKind(args.Config, r, "dart_test"):
		kind = "dart_test"
	case isMain(main) && strings.HasPrefix(main, "bin/") && hasKind(args.Config, r, "dart_binary"):
		kind = "dart_binary"
	case hasKind(args.Config, r, "dart_library") && r.Name() == pkgName && r.Attr("srcs") == nil:
		kind = "dart_library"
	}
	if kind == "" {
		return nil, nil
	}
	// Gazelle maps the kind of the rule it gets here, as it does for any other.
	g := rule.NewRule(kind, r.Name())
	imports := newImportSet("")
	if kind == "dart_library" {
		return g, imports
	}
	g.SetAttr("main", main)
	srcs := r.AttrStrings("srcs")
	if len(srcs) > 0 {
		g.SetAttr("srcs", srcs)
	}
	for _, f := range append([]string{main}, srcs...) {
		d, err := parseDartDirectives(filepath.Join(args.Dir, filepath.FromSlash(f)))
		if err != nil {
			continue
		}
		for _, imp := range d.Imports {
			if strings.HasPrefix(refPath(f, imp.URI, pkgName), "lib/") {
				imports.packages[pkgName] = true
			} else {
				imports.note(imp)
			}
		}
	}
	return g, imports
}

func removeTag(r *rule.Rule, tag string) {
	var rest []string
	for _, t := range r.AttrStrings("tags") {
		if t != tag {
			rest = append(rest, t)
		}
	}
	if len(rest) == 0 {
		r.DelAttr("tags")
		return
	}
	r.SetAttr("tags", rest)
}

func joinAnd(s []string) string {
	if len(s) < 2 {
		return strings.Join(s, "")
	}
	return strings.Join(s[:len(s)-1], ", ") + " and " + s[len(s)-1]
}
