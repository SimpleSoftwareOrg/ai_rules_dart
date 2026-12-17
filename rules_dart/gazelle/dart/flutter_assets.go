package dart

import (
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
)

// `# gazelle:flutter_pubspec_srcs off` disables updating `pubspec_srcs` on
// `flutter_application` targets (`on` or `true` restores the default).
const flutterPubspecSrcsDirective = "flutter_pubspec_srcs"

func flutterPubspecSrcsEnabled(c *config.Config) bool {
	if c == nil || c.Exts == nil {
		return true
	}
	v, ok := c.Exts[flutterPubspecSrcsDirective].(bool)
	if !ok {
		return true
	}
	return v
}

// pubspecSrcsFromPackage reads `pubspec.yaml` in dir and returns the sorted,
// deduplicated list of `pubspec_srcs` patterns for its `flutter:` assets,
// fonts, shaders, and licenses.
func pubspecSrcsFromPackage(dir string) []string {
	data, err := os.ReadFile(filepath.Join(dir, "pubspec.yaml"))
	if err != nil {
		return nil
	}
	entries := parseFlutterAssetEntries(string(data))
	if len(entries) == 0 {
		return nil
	}
	return pubspecSrcsPatterns(dir, entries)
}

// hasFlutterPluginBlock reports whether `pubspec.yaml` src has a `flutter:` ->
// `plugin:` block. It is used solely for diagnostics when `plugins.json` is not
// available in runfiles; all plugin metadata is computed by rules_flutter.
func hasFlutterPluginBlock(src string) bool {
	inFlutter := false
	flutterIndent := -1
	childIndent := -1

	for _, raw := range strings.Split(src, "\n") {
		cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			continue
		}
		indent := len(cleaned) - len(strings.TrimLeft(cleaned, " \t"))
		if indent == 0 {
			inFlutter = false
			flutterIndent = -1
			childIndent = -1
			k, v, ok := splitYamlKeyValue(trimmed)
			if ok && k == "flutter" {
				if v != "" {
					m := parseFlowMapping(v)
					_, has := m["plugin"]
					return has
				}
				inFlutter = true
				flutterIndent = 0
			}
			continue
		}
		if !inFlutter || indent <= flutterIndent {
			inFlutter = false
			continue
		}
		if childIndent == -1 {
			childIndent = indent
		}
		if indent == childIndent {
			k, _, ok := splitYamlKeyValue(trimmed)
			if ok && k == "plugin" {
				return true
			}
		}
	}
	return false
}

// parseFlutterAssetEntries extracts raw asset, font, shader, license, and
// deferred-component asset path entries from `pubspec.yaml` source text.
func parseFlutterAssetEntries(src string) []string {
	var out []string
	lines := strings.Split(src, "\n")
	i := 0
	for i < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[i], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			i++
			continue
		}
		indent := lineIndent(cleaned)
		if indent != 0 {
			i++
			continue
		}
		k, v, ok := splitYamlKeyValue(trimmed)
		if !ok || k != "flutter" || v != "" {
			i++
			continue
		}
		i++
		out = append(out, parseFlutterSection(lines, &i, 0)...)
	}
	return out
}

func parseFlutterSection(lines []string, idx *int, flutterIndent int) []string {
	var out []string
	secIndent := -1
	for *idx < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			*idx++
			continue
		}
		indent := lineIndent(cleaned)
		if indent <= flutterIndent {
			return out
		}
		if secIndent == -1 {
			secIndent = indent
		}
		if indent > secIndent {
			*idx++
			continue
		}
		k, v, ok := splitYamlKeyValue(trimmed)
		*idx++
		if !ok {
			continue
		}
		switch k {
		case "assets", "shaders", "licenses":
			if v != "" {
				out = append(out, parseFlowAssetList(v)...)
			} else {
				out = append(out, parseBlockPathOrMapList(lines, idx, secIndent, "path", true)...)
			}
		case "fonts":
			if v == "" {
				out = append(out, parseFontsBlock(lines, idx, secIndent)...)
			}
		case "deferred-components":
			if v == "" {
				out = append(out, parseDeferredComponentsBlock(lines, idx, secIndent)...)
			}
		}
	}
	return out
}

func parseBlockPathOrMapList(lines []string, idx *int, parentIndent int, mapKey string, allowScalar bool) []string {
	var out []string
	dashIndent := -1
	for *idx < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			*idx++
			continue
		}
		indent := lineIndent(cleaned)
		if indent <= parentIndent {
			return out
		}
		if dashIndent == -1 {
			if !isYamlListItem(trimmed) {
				return out
			}
			dashIndent = indent
		}
		if indent != dashIndent || !isYamlListItem(trimmed) {
			*idx++
			continue
		}
		rest := yamlListItemBody(trimmed)
		*idx++
		mapIndent := -1
		if rest != "" && !strings.HasPrefix(rest, "{") {
			if _, _, ok := splitYamlKeyValue(rest); ok {
				// Sibling keys align with the start of the first key after `-`.
				afterDash := strings.TrimPrefix(trimmed, "-")
				mapIndent = indent + 1 + (len(afterDash) - len(strings.TrimLeft(afterDash, " \t")))
			}
		}
		if val, handled := parseListItemHead(rest, mapKey, allowScalar); handled {
			if val != "" {
				out = append(out, val)
			}
			// Also consume remaining lines of this list item cleanly.
			skipOrReadItemContinuation(lines, idx, dashIndent, mapIndent, mapKey, &out, val != "")
		} else {
			skipOrReadItemContinuation(lines, idx, dashIndent, mapIndent, mapKey, &out, false)
		}
	}
	return out
}

func parseListItemHead(rest, mapKey string, allowScalar bool) (val string, handled bool) {
	if rest == "" {
		return "", false
	}
	if strings.HasPrefix(rest, "{") {
		m := parseFlowMapping(rest)
		if v, ok := m[mapKey]; ok {
			return unquoteYaml(v), true
		}
		return "", true
	}
	if k, v, ok := splitYamlKeyValue(rest); ok {
		if k == mapKey && v != "" {
			return unquoteYaml(v), true
		}
		return "", false
	}
	if allowScalar {
		return unquoteYaml(rest), true
	}
	return "", true
}

func skipOrReadItemContinuation(lines []string, idx *int, dashIndent, itemIndent int, mapKey string, out *[]string, found bool) {
	for *idx < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			*idx++
			continue
		}
		indent := lineIndent(cleaned)
		if indent <= dashIndent {
			return
		}
		if itemIndent == -1 {
			itemIndent = indent
		}
		if indent == itemIndent && !found {
			if k, v, ok := splitYamlKeyValue(trimmed); ok && k == mapKey && v != "" {
				*out = append(*out, unquoteYaml(v))
				found = true
			}
		}
		*idx++
	}
}

func parseFontsBlock(lines []string, idx *int, fontsIndent int) []string {
	var out []string
	dashIndent := -1
	for *idx < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			*idx++
			continue
		}
		indent := lineIndent(cleaned)
		if indent <= fontsIndent {
			return out
		}
		if dashIndent == -1 {
			if !isYamlListItem(trimmed) {
				return out
			}
			dashIndent = indent
		}
		if indent != dashIndent || !isYamlListItem(trimmed) {
			*idx++
			continue
		}
		rest := yamlListItemBody(trimmed)
		*idx++
		if k, v, ok := splitYamlKeyValue(rest); ok && k == "fonts" {
			if v != "" {
				out = append(out, parseFlowFontList(v)...)
			} else {
				out = append(out, parseBlockPathOrMapList(lines, idx, dashIndent, "asset", false)...)
			}
			continue
		}
		// Scan deeper keys of this font family for `fonts:`.
		famKeyIndent := -1
		for *idx < len(lines) {
			c2 := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
			t2 := strings.TrimSpace(c2)
			if t2 == "" {
				*idx++
				continue
			}
			i2 := lineIndent(c2)
			if i2 <= dashIndent {
				break
			}
			if famKeyIndent == -1 {
				famKeyIndent = i2
			}
			if i2 == famKeyIndent {
				if k, v, ok := splitYamlKeyValue(t2); ok && k == "fonts" {
					*idx++
					if v != "" {
						out = append(out, parseFlowFontList(v)...)
					} else {
						out = append(out, parseBlockPathOrMapList(lines, idx, famKeyIndent, "asset", false)...)
					}
					continue
				}
			}
			*idx++
		}
	}
	return out
}

func parseDeferredComponentsBlock(lines []string, idx *int, parentIndent int) []string {
	var out []string
	dashIndent := -1
	for *idx < len(lines) {
		cleaned := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			*idx++
			continue
		}
		indent := lineIndent(cleaned)
		if indent <= parentIndent {
			return out
		}
		if dashIndent == -1 {
			if !isYamlListItem(trimmed) {
				return out
			}
			dashIndent = indent
		}
		if indent != dashIndent || !isYamlListItem(trimmed) {
			*idx++
			continue
		}
		rest := yamlListItemBody(trimmed)
		*idx++
		if k, v, ok := splitYamlKeyValue(rest); ok && k == "assets" {
			if v != "" {
				out = append(out, parseFlowAssetList(v)...)
			} else {
				out = append(out, parseBlockPathOrMapList(lines, idx, dashIndent, "path", true)...)
			}
			continue
		}
		compKeyIndent := -1
		for *idx < len(lines) {
			c2 := stripYamlComment(strings.TrimRight(lines[*idx], "\r"))
			t2 := strings.TrimSpace(c2)
			if t2 == "" {
				*idx++
				continue
			}
			i2 := lineIndent(c2)
			if i2 <= dashIndent {
				break
			}
			if compKeyIndent == -1 {
				compKeyIndent = i2
			}
			if i2 == compKeyIndent {
				if k, v, ok := splitYamlKeyValue(t2); ok && k == "assets" {
					*idx++
					if v != "" {
						out = append(out, parseFlowAssetList(v)...)
					} else {
						out = append(out, parseBlockPathOrMapList(lines, idx, compKeyIndent, "path", true)...)
					}
					continue
				}
			}
			*idx++
		}
	}
	return out
}

func parseFlowAssetList(s string) []string {
	var out []string
	for _, item := range splitFlowList(s) {
		if strings.HasPrefix(item, "{") {
			if v, ok := parseFlowMapping(item)["path"]; ok && v != "" {
				out = append(out, unquoteYaml(v))
			}
		} else if item != "" {
			out = append(out, unquoteYaml(item))
		}
	}
	return out
}

func parseFlowFontList(s string) []string {
	var out []string
	for _, item := range splitFlowList(s) {
		if strings.HasPrefix(item, "{") {
			if v, ok := parseFlowMapping(item)["asset"]; ok && v != "" {
				out = append(out, unquoteYaml(v))
			}
		}
	}
	return out
}

func splitFlowList(s string) []string {
	s = strings.TrimSpace(s)
	if len(s) < 2 || s[0] != '[' || s[len(s)-1] != ']' {
		return nil
	}
	inner := s[1 : len(s)-1]
	var items []string
	depth := 0
	inSingle, inDouble := false, false
	start := 0
	for i := 0; i < len(inner); i++ {
		c := inner[i]
		switch {
		case c == '\'' && !inDouble:
			inSingle = !inSingle
		case c == '"' && !inSingle:
			if i == 0 || inner[i-1] != '\\' {
				inDouble = !inDouble
			}
		case inSingle || inDouble:
		case c == '{' || c == '[':
			depth++
		case c == '}' || c == ']':
			if depth > 0 {
				depth--
			}
		case c == ',' && depth == 0:
			items = append(items, strings.TrimSpace(inner[start:i]))
			start = i + 1
		}
	}
	if tail := strings.TrimSpace(inner[start:]); tail != "" {
		items = append(items, tail)
	}
	return items
}

func lineIndent(s string) int {
	return len(s) - len(strings.TrimLeft(s, " \t"))
}

func isYamlListItem(trimmed string) bool {
	return trimmed == "-" || strings.HasPrefix(trimmed, "- ") || strings.HasPrefix(trimmed, "-\t")
}

func yamlListItemBody(trimmed string) string {
	return strings.TrimSpace(strings.TrimPrefix(trimmed, "-"))
}

// pubspecSrcsPatterns converts raw `flutter:` asset/font/shader/license entries
// into sorted, deduplicated Bazel glob patterns under pkgDir.
func pubspecSrcsPatterns(pkgDir string, entries []string) []string {
	seen := map[string]bool{}
	for _, raw := range entries {
		norm, trailingSlash, ok := cleanFlutterAssetPath(raw)
		if !ok {
			continue
		}
		if strings.HasPrefix(norm, "packages/") {
			// Assets starting with packages/<name>/ live in that dependency's lib/
			// (`resources`), not in the consuming app's directory.
			continue
		}
		isDir := trailingSlash
		if !isDir && pkgDir != "" {
			if info, err := os.Stat(filepath.Join(pkgDir, filepath.FromSlash(norm))); err == nil && info.IsDir() {
				isDir = true
			}
		}
		if isDir {
			seen[norm+"/*"] = true
			if pkgDir != "" {
				fsDir := filepath.Join(pkgDir, filepath.FromSlash(norm))
				if dirEntries, err := os.ReadDir(fsDir); err == nil {
					for _, de := range dirEntries {
						if de.IsDir() && isResolutionVariantDir(de.Name()) {
							seen[norm+"/"+de.Name()+"/*"] = true
						}
					}
				}
			}
			continue
		}
		seen[norm] = true
		if pkgDir != "" {
			parent := path.Dir(norm)
			base := path.Base(norm)
			parentFS := pkgDir
			if parent != "." {
				parentFS = filepath.Join(pkgDir, filepath.FromSlash(parent))
			}
			if dirEntries, err := os.ReadDir(parentFS); err == nil {
				for _, de := range dirEntries {
					if !de.IsDir() || !isResolutionVariantDir(de.Name()) {
						continue
					}
					candidate := filepath.Join(parentFS, de.Name(), base)
					if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
						relVariant := path.Join(parent, de.Name(), base)
						seen[relVariant] = true
					}
				}
			}
		}
	}
	if len(seen) == 0 {
		return nil
	}
	out := make([]string, 0, len(seen))
	for p := range seen {
		out = append(out, p)
	}
	sort.Strings(out)
	return out
}

func cleanFlutterAssetPath(raw string) (cleaned string, trailingSlash bool, ok bool) {
	s := strings.TrimSpace(raw)
	s = strings.ReplaceAll(s, "\\", "/")
	if s == "" || strings.HasPrefix(s, "/") || (len(s) >= 2 && s[1] == ':' && isASCIIAlpha(s[:1])) {
		return "", false, false
	}
	trailingSlash = strings.HasSuffix(s, "/")
	for strings.HasPrefix(s, "./") {
		s = strings.TrimPrefix(s, "./")
	}
	s = strings.TrimRight(s, "/")
	if s == "" {
		return "", false, false
	}
	c := path.Clean(s)
	if c == "." || c == ".." || strings.HasPrefix(c, "../") {
		return "", false, false
	}
	return c, trailingSlash, true
}

// isResolutionVariantDir reports whether name matches Flutter's resolution
// variant directory convention (`<number>x`, e.g. `1.5x`, `2.0x`, `3.0x`).
func isResolutionVariantDir(name string) bool {
	if len(name) < 2 || !strings.HasSuffix(name, "x") {
		return false
	}
	num := name[:len(name)-1]
	dotSeen := false
	digitsBeforeDot := 0
	digitsAfterDot := 0
	for i := 0; i < len(num); i++ {
		c := num[i]
		if c == '.' {
			if dotSeen || digitsBeforeDot == 0 {
				return false
			}
			dotSeen = true
			continue
		}
		if c < '0' || c > '9' {
			return false
		}
		if dotSeen {
			digitsAfterDot++
		} else {
			digitsBeforeDot++
		}
	}
	if dotSeen && digitsAfterDot == 0 {
		return false
	}
	return digitsBeforeDot > 0
}
