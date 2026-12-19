package dart

// First-party package discovery from pubspec.yaml `workspace:` lists and
// `path:` dependencies so intra-repo imports resolve to the repository's own
// library labels (`//pkg:name`) instead of a pub hub (`@hub//:pkg`), even
// during partial Gazelle runs (`bazel run //:gazelle -- apps/app`), when a
// package is referenced only via `path:` outside `workspace:`, or when
// multiple packages share a folder basename.

import (
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
)

type localPackageIndex struct {
	// workspaceByPkg maps pubspec package name -> repo-relative directory for
	// members declared in root pubspec.yaml `workspace:` and any transitive
	// `path:` dependencies reachable from them.
	workspaceByPkg map[string]string
	// workspaceDirs records repo-relative directories belonging to workspace
	// members so indexed RuleIndex matches inside workspace take priority.
	workspaceDirs map[string]bool
	// pathDepsByPkg caches per-directory (importer rel -> dep name -> target rel).
	pathDepsByPkg map[string]map[string]string
}

func (d *dartLang) localPackages(c *config.Config) *localPackageIndex {
	d.localMu.Lock()
	defer d.localMu.Unlock()
	if d.localPkgs != nil {
		return d.localPkgs
	}
	idx := buildLocalPackageIndex(c.RepoRoot)
	d.localPkgs = idx
	return idx
}

func (d *dartLang) pathDepTarget(c *config.Config, pkgRel, depPkg string) (string, bool) {
	if c == nil || c.RepoRoot == "" {
		return "", false
	}
	idx := d.localPackages(c)
	d.localMu.Lock()
	defer d.localMu.Unlock()
	deps := idx.loadPathDeps(c.RepoRoot, pkgRel)
	target, ok := deps[depPkg]
	return target, ok
}

func (d *dartLang) isWorkspaceMemberDir(c *config.Config, rel string) bool {
	if c == nil || c.RepoRoot == "" {
		return false
	}
	return d.localPackages(c).workspaceDirs[rel]
}

func (d *dartLang) workspaceMemberDir(c *config.Config, pkg string) (string, bool) {
	if c == nil || c.RepoRoot == "" {
		return "", false
	}
	rel, ok := d.localPackages(c).workspaceByPkg[pkg]
	return rel, ok
}

func buildLocalPackageIndex(repoRoot string) *localPackageIndex {
	idx := &localPackageIndex{
		workspaceByPkg: map[string]string{},
		workspaceDirs:  map[string]bool{},
		pathDepsByPkg:  map[string]map[string]string{},
	}
	if repoRoot == "" {
		return idx
	}
	rootData, err := os.ReadFile(filepath.Join(repoRoot, "pubspec.yaml"))
	if err != nil {
		return idx
	}
	patterns := parsePubspecWorkspace(string(rootData))
	queue := expandWorkspacePatterns(repoRoot, patterns)
	for _, memberRel := range queue {
		idx.workspaceDirs[memberRel] = true
		if name := ParsePubspecName(filepath.Join(repoRoot, filepath.FromSlash(memberRel))); name != "" {
			if _, exists := idx.workspaceByPkg[name]; !exists {
				idx.workspaceByPkg[name] = memberRel
			}
		}
	}
	// BFS transitive `path:` dependencies starting from root and workspace
	// members so any repo-local path package referenced inside the graph
	// (even outside the `workspace:` list) is known.
	seen := map[string]bool{}
	bfs := append([]string{""}, queue...)
	for len(bfs) > 0 {
		cur := bfs[0]
		bfs = bfs[1:]
		if seen[cur] {
			continue
		}
		seen[cur] = true
		for depName, targetRel := range idx.loadPathDeps(repoRoot, cur) {
			if _, exists := idx.workspaceByPkg[depName]; !exists {
				actual := ParsePubspecName(filepath.Join(repoRoot, filepath.FromSlash(targetRel)))
				if actual == "" || actual == depName {
					idx.workspaceByPkg[depName] = targetRel
				}
			}
			if !seen[targetRel] {
				bfs = append(bfs, targetRel)
			}
		}
	}
	return idx
}

func (idx *localPackageIndex) loadPathDeps(repoRoot, pkgRel string) map[string]string {
	if cached, ok := idx.pathDepsByPkg[pkgRel]; ok {
		return cached
	}
	out := map[string]string{}
	data, err := os.ReadFile(filepath.Join(repoRoot, filepath.FromSlash(pkgRel), "pubspec.yaml"))
	if err == nil {
		for depName, rawPath := range parsePubspecPathDeps(string(data)) {
			if targetRel, ok := resolveRepoRelativePath(repoRoot, pkgRel, rawPath); ok {
				out[depName] = targetRel
			}
		}
	}
	idx.pathDepsByPkg[pkgRel] = out
	return out
}

func resolveRepoRelativePath(repoRoot, baseRel, rawPath string) (string, bool) {
	norm := strings.ReplaceAll(strings.TrimSpace(rawPath), "\\", "/")
	if norm == "" || path.IsAbs(norm) || filepath.IsAbs(rawPath) {
		return "", false
	}
	joined := path.Clean(path.Join(baseRel, norm))
	if joined == ".." || strings.HasPrefix(joined, "../") {
		return "", false
	}
	if joined == "." {
		joined = ""
	}
	pubspecPath := filepath.Join(repoRoot, filepath.FromSlash(joined), "pubspec.yaml")
	if _, err := os.Stat(pubspecPath); err != nil {
		return "", false
	}
	return joined, true
}

func expandWorkspacePatterns(repoRoot string, patterns []string) []string {
	seen := map[string]bool{}
	var out []string
	addIfPackage := func(rel string) {
		rel = path.Clean(strings.ReplaceAll(rel, "\\", "/"))
		if rel == "." {
			rel = ""
		}
		if rel == ".." || strings.HasPrefix(rel, "../") || seen[rel] {
			return
		}
		if _, err := os.Stat(filepath.Join(repoRoot, filepath.FromSlash(rel), "pubspec.yaml")); err == nil {
			seen[rel] = true
			out = append(out, rel)
		}
	}

	for _, pat := range patterns {
		norm := strings.ReplaceAll(strings.TrimSpace(pat), "\\", "/")
		norm = strings.TrimPrefix(norm, "./")
		norm = strings.TrimSuffix(norm, "/")
		if norm == "" || path.IsAbs(norm) || norm == ".." || strings.HasPrefix(norm, "../") {
			continue
		}
		if !strings.ContainsAny(norm, "*?[") {
			addIfPackage(norm)
			continue
		}
		matches, err := filepath.Glob(filepath.Join(repoRoot, filepath.FromSlash(norm)))
		if err != nil {
			continue
		}
		sort.Strings(matches)
		for _, m := range matches {
			rel, err := filepath.Rel(repoRoot, m)
			if err != nil {
				continue
			}
			addIfPackage(filepath.ToSlash(rel))
		}
	}
	sort.Strings(out)
	return out
}

// parsePubspecWorkspace extracts entries of top-level `workspace:` from pubspec YAML.
func parsePubspecWorkspace(src string) []string {
	var out []string
	inWorkspace := false
	listIndent := -1

	for _, raw := range strings.Split(src, "\n") {
		cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			continue
		}
		indent := len(cleaned) - len(strings.TrimLeft(cleaned, " \t"))
		if indent == 0 {
			inWorkspace = false
			listIndent = -1
			key, val, ok := splitYamlKeyValue(trimmed)
			if ok && key == "workspace" {
				if val != "" {
					out = append(out, parseFlowList(val)...)
				} else {
					inWorkspace = true
				}
			}
			continue
		}
		if !inWorkspace {
			continue
		}
		if listIndent == -1 {
			listIndent = indent
		}
		if indent < listIndent {
			inWorkspace = false
			continue
		}
		if strings.HasPrefix(trimmed, "-") {
			item := strings.TrimSpace(strings.TrimPrefix(trimmed, "-"))
			if v := unquoteYaml(item); v != "" {
				out = append(out, v)
			}
		}
	}
	return out
}

func parseFlowList(s string) []string {
	s = strings.TrimSpace(s)
	if len(s) < 2 || s[0] != '[' || s[len(s)-1] != ']' {
		return nil
	}
	inner := s[1 : len(s)-1]
	var out []string
	var cur strings.Builder
	inSingle, inDouble := false, false
	flush := func() {
		if v := unquoteYaml(cur.String()); v != "" {
			out = append(out, v)
		}
		cur.Reset()
	}
	for i := 0; i < len(inner); i++ {
		c := inner[i]
		switch {
		case c == '\'' && !inDouble:
			inSingle = !inSingle
			cur.WriteByte(c)
		case c == '"' && !inSingle:
			if i == 0 || inner[i-1] != '\\' {
				inDouble = !inDouble
			}
			cur.WriteByte(c)
		case c == ',' && !inSingle && !inDouble:
			flush()
		default:
			cur.WriteByte(c)
		}
	}
	flush()
	return out
}

// parsePubspecPathDeps extracts `<pkg>: <path>` for `path:` dependencies under
// `dependencies:`, `dev_dependencies:`, and `dependency_overrides:`.
func parsePubspecPathDeps(src string) map[string]string {
	out := map[string]string{}
	inSection := false
	sectionIndent := -1
	curPkg := ""
	pkgIndent := -1
	pkgChildIndent := -1

	addFlowDep := func(pkg, flow string) {
		if pkg == "" {
			return
		}
		m := parseFlowMapping(flow)
		if p, ok := m["path"]; ok {
			if unq := unquoteYaml(p); unq != "" {
				out[pkg] = unq
			}
		}
	}

	for _, raw := range strings.Split(src, "\n") {
		cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			continue
		}
		indent := len(cleaned) - len(strings.TrimLeft(cleaned, " \t"))
		if indent == 0 {
			inSection = false
			sectionIndent = -1
			curPkg = ""
			pkgIndent = -1
			pkgChildIndent = -1
			key, val, ok := splitYamlKeyValue(trimmed)
			if ok && (key == "dependencies" || key == "dev_dependencies" || key == "dependency_overrides") {
				if val != "" {
					for k, v := range parseFlowMapping(val) {
						addFlowDep(k, v)
					}
				} else {
					inSection = true
				}
			}
			continue
		}
		if !inSection {
			continue
		}
		if sectionIndent == -1 {
			sectionIndent = indent
		}
		if indent < sectionIndent {
			inSection = false
			curPkg = ""
			pkgChildIndent = -1
			continue
		}
		if indent == sectionIndent {
			curPkg = ""
			pkgIndent = -1
			pkgChildIndent = -1
			key, val, ok := splitYamlKeyValue(trimmed)
			if ok {
				if val != "" {
					addFlowDep(key, val)
				} else {
					curPkg = key
					pkgIndent = indent
				}
			}
			continue
		}
		if curPkg != "" && indent > pkgIndent {
			if pkgChildIndent == -1 {
				pkgChildIndent = indent
			}
			if indent < pkgChildIndent {
				curPkg = ""
				pkgChildIndent = -1
				continue
			}
			if indent == pkgChildIndent {
				key, val, ok := splitYamlKeyValue(trimmed)
				if ok && key == "path" {
					if v := unquoteYaml(val); v != "" {
						out[curPkg] = v
					}
				}
			}
		}
	}
	return out
}
