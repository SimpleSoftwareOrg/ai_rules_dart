package dart

import (
	"sort"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
	"github.com/bazelbuild/bazel-gazelle/repo"
	"github.com/bazelbuild/bazel-gazelle/resolve"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

// Imports returns the import specifications for a rule.
// These are used to build the import index for dependency resolution.
func (d *dartLang) Imports(c *config.Config, r *rule.Rule, f *rule.File) []resolve.ImportSpec {
	// A dart_library provides its rule name as an import, plus its
	// `package_name` attr when that differs — imports use the Dart package
	// name (`package:<package_name>/...`), which need not match the Bazel
	// target name.
	isDart := hasKind(c, r, "dart_library")
	isFlutter := hasKind(c, r, "flutter_library")
	if !isDart && !isFlutter {
		return nil
	}
	// A split module is found by the libraries it owns, not by its own name,
	// which could be a pub package's.
	if isDart && isModule(c, r) {
		return moduleSpecs(c, r, f)
	}
	specs := []resolve.ImportSpec{
		{Lang: dartName, Imp: r.Name()},
	}
	if pkgName := r.AttrString("package_name"); pkgName != "" && pkgName != r.Name() {
		specs = append(specs, resolve.ImportSpec{Lang: dartName, Imp: pkgName})
	}
	return specs
}

// Embeds returns rules that this rule embeds (not used for Dart).
func (d *dartLang) Embeds(r *rule.Rule, from label.Label) []label.Label {
	return nil
}

// Resolve resolves import dependencies for a rule.
func (d *dartLang) Resolve(c *config.Config, ix *resolve.RuleIndex, rc *repo.RemoteCache, r *rule.Rule, rawImports interface{}, from label.Label) {
	is, ok := rawImports.(*importSet)
	if !ok || is == nil {
		return
	}

	var deps []string
	for _, pkg := range is.SortedPackages() {
		// Skip self-references (importing own package)
		if pkg == r.Name() || pkg == is.self {
			continue
		}

		// Check for gazelle:resolve override first
		spec := resolve.ImportSpec{Lang: dartName, Imp: pkg}
		if override, ok := resolve.FindRuleWithOverride(c, spec, dartName); ok {
			deps = append(deps, override.Rel(from.Repo, from.Pkg).String())
			continue
		}

		// A split package (split.go): each import to the module that owns
		// the library; what no module owns falls through to the package's
		// own target.
		modules, missing := resolveModules(c, ix, pkg, is.paths[pkg], from)
		deps = append(deps, modules...)
		if len(modules) > 0 && !missing {
			continue
		}

		// Try to find in the rule index (first-party deps). Skip exact
		// self-matches (a rule whose package_name is indexed can match its
		// own import set) but keep legitimate intra-package cross-target
		// deps — those are filtered above only when pkg == r.Name().
		matches := ix.FindRulesByImportWithConfig(c, spec, dartName)
		matched := false
		for _, m := range matches {
			if m.IsSelfImport(from) {
				continue
			}
			deps = append(deps, m.Label.Rel(from.Repo, from.Pkg).String())
			matched = true
			break
		}
		if matched {
			continue
		}

		// A pub package, in the hub (pub_hub.go).
		deps = append(deps, d.pubLabelFor(c, is, pkg).String())
	}

	deps = append(deps, is.local...)
	if len(deps) > 0 {
		sort.Strings(deps)
		r.SetAttr("deps", deps)
	}
}
