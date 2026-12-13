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
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/merger"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

// splitOwns reports whether the split wrote r and may change or delete it.
func splitOwns(r *rule.Rule) bool {
	return hasTag(r, splitTag) && !r.ShouldKeep()
}

// isModule reports whether r is a module of the split: an owned library that
// points at the package's metadata (the library without sources does not).
func isModule(r *rule.Rule) bool {
	return r.Kind() == "dart_library" && splitOwns(r) && r.Attr("package") != nil
}

func isMainKind(kind string) bool { return kind == "dart_binary" || kind == "dart_test" }

// splitAttrs are the attributes the split writes, per kind.
var splitAttrs = map[string]map[string]bool{
	"dart_library":          {"name": true, "srcs": true, "package": true, "deps": true, "tags": true, "visibility": true},
	"dart_package_metadata": {"name": true, "package_name": true, "language_version": true, "tags": true},
	"dart_binary":           {"name": true, "main": true, "srcs": true, "deps": true, "tags": true},
	"dart_test":             {"name": true, "main": true, "srcs": true, "deps": true, "tags": true},
}

// handEdits returns the attributes a person added to or changed on an owned rule.
func handEdits(r *rule.Rule) []string {
	var out []string
	for _, k := range r.AttrKeys() {
		v := r.AttrStrings(k)
		switch {
		case !splitAttrs[r.Kind()][k], hasKeep(r, k),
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
func logLostEdits(rel string, gone []*rule.Rule) {
	for _, r := range gone {
		if e := handEdits(r); len(e) > 0 {
			log.Printf("dart: %s: :%s is removed, and with it what was set on it by hand: %s.",
				rootLabel(rel), r.Name(), strings.Join(e, ", "))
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
func umbrellaBlocked(f *rule.File, pkgName string) bool {
	r := ruleNamed(f, pkgName)
	return r != nil && r.Kind() == "dart_library" && r.Attr("srcs") != nil &&
		(r.AttrStrings("srcs") == nil || r.ShouldKeep() || hasKeep(r, "srcs"))
}

// warnSharedSources names the libraries of a person that list files the modules
// have too. They stay as they are, and nothing the split writes uses them.
func warnSharedSources(args language.GenerateArgs, p *splitPackage) {
	if args.File == nil {
		return
	}
	for _, r := range args.File.Rules {
		if r.Kind() != "dart_library" || splitOwns(r) || r.Name() == p.pkg {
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

// localRefs returns the targets and files of its own package that a rule of the
// file names, in any attribute, without the leading colon. It reads the strings
// in the file's text, so it also finds those in a `select` or a `glob`.
func localRefs(args language.GenerateArgs, r *rule.Rule) map[string]bool {
	refs := map[string]bool{}
	add := func(s string) {
		refs[strings.TrimPrefix(strings.TrimPrefix(s, "//"+args.Rel), ":")] = true
	}
	for _, k := range r.AttrKeys() {
		if k == "name" || k == "tags" {
			continue
		}
		start, end := r.Attr(k).Span()
		if start.Byte < end.Byte && end.Byte <= len(args.File.Content) {
			for _, m := range quotedRe.FindAllSubmatch(args.File.Content[start.Byte:end.Byte], -1) {
				add(string(m[1]) + string(m[2]))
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
		if r.Kind() == "dart_package_metadata" && splitOwns(r) && ":"+r.Name() != current {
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

// retireSplit takes the split's rules out of a BUILD file that it no longer
// writes: the split is off, or code generation writes the package (codegen) and
// puts the rules of replaced in the same file.
//
// Owned rules go, with two exceptions that only lose the tag, so they are a
// person's from then on: one that a rule of replaced merges into, and a binary
// or test on which a person set an attribute. The metadata stays while a rule
// that stays names it. The result holds the rules whose `deps` Gazelle has kept
// on the modules, to be resolved again; what Gazelle cannot correct is logged.
func retireSplit(args language.GenerateArgs, codegen bool, replaced []*rule.Rule) language.GenerateResult {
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
		if isMainKind(g.Kind()) || g.Name() == pkgName {
			if r, err := merger.Match(f.Rules, g, dartKinds[g.Kind()], args.Config.AliasMap); err == nil && r != nil {
				merged[r] = true
			}
		}
	}

	var gone, stay, metas []*rule.Rule
	modules, mains, umbrella := 0, 0, false
	for _, r := range f.Rules {
		switch {
		case !splitOwns(r):
			stay = append(stay, r)
		case r.Kind() == "dart_package_metadata":
			metas = append(metas, r)
		case merged[r] && !isModule(r), isMainKind(r.Kind()) && len(handEdits(r)) > 0:
			removeTag(r, splitTag)
			stay = append(stay, r)
		default:
			gone = append(gone, r)
			switch {
			case isMainKind(r.Kind()):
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
	case codegen:
		log.Printf("dart: %s: the package has code generation, so %s are removed; its one library replaces them.",
			rootLabel(args.Rel), joinAnd(what))
	case splitLimitOf(args.Config) == 0:
		log.Printf("dart: %s: %s is off, so %s are removed; the per-directory rules replace them.",
			rootLabel(args.Rel), splitLimitDirective, joinAnd(what))
	default:
		log.Printf("dart: %s: this is not the directory of a split package any more, so %s are removed.",
			rootLabel(args.Rel), joinAnd(what))
	}
	logLostEdits(args.Rel, gone)

	goneNames := map[string]bool{}
	for _, r := range gone {
		goneNames[r.Name()] = true
		r.Delete()
	}
	var moved []string // rules that stay, with files of lib/, bin/ or test/
	for _, r := range stay {
		if merged[r] {
			continue
		}
		refs := localRefs(args, r)
		var dangling []string
		inPackageDirs := false
		for _, s := range sortedKeys(refs) {
			if goneNames[s] {
				dangling = append(dangling, ":"+s)
			}
			if _, inside := codegenScope("", s); inside && strings.Contains(s, "/") {
				inPackageDirs = true
			}
		}
		if g, imports := refreshDeps(args, pkgName, r); g != nil && len(dangling) > 0 {
			res.Gen = append(res.Gen, g)
			res.Imports = append(res.Imports, imports)
			dangling = nil
			if r.Kind() == "dart_library" {
				log.Printf("dart: %s: :%s is not the split's, so it stays, but it has no sources and no modules to "+
					"depend on any more. Remove it, or write its `deps`.", rootLabel(args.Rel), r.Name())
			}
		}
		if len(dangling) > 0 {
			log.Printf("dart: %s: :%s is not the split's, so it stays as it is, but it names %s, which no longer exists. Correct it by hand.",
				rootLabel(args.Rel), r.Name(), listSome(dangling))
		}
		if inPackageDirs {
			moved = append(moved, ":"+r.Name())
		}
	}
	if !codegen && len(moved) > 0 {
		log.Printf("dart: %s: rules that are not the split's stay, but their files are in directories that have "+
			"BUILD files of their own now: %s. Move the rules there.", rootLabel(args.Rel), strings.Join(moved, ", "))
	}
	return res
}

// refreshDeps returns a rule to merge into r so that Gazelle resolves its
// `deps` again, for a rule of a person whose `deps` the split kept up to date: the
// binary or test of a file of bin/ or test/, and the package's library without
// sources (which then has none). It returns nil for any other.
func refreshDeps(args language.GenerateArgs, pkgName string, r *rule.Rule) (*rule.Rule, *importSet) {
	main := strings.TrimPrefix(r.AttrString("main"), ":")
	isPkgMain := isMainKind(r.Kind()) && isMain(main)
	isUmbrella := r.Kind() == "dart_library" && r.Name() == pkgName && r.Attr("srcs") == nil
	if r.ShouldKeep() || !isPkgMain && !isUmbrella || r.Attr("srcs") != nil && r.AttrStrings("srcs") == nil {
		return nil, nil
	}
	g := rule.NewRule(r.Kind(), r.Name())
	imports := newImportSet("")
	if isUmbrella {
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
