package dart

import (
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

const (
	// `# gazelle:dart_flutter_rules on` makes Gazelle emit `flutter_library`
	// and `flutter_test` instead of `dart_library` and `dart_test` for packages
	// whose `pubspec.yaml` depends on `flutter: sdk: flutter`. `off` or `false`
	// switches it off again below.
	flutterRulesDirective = "dart_flutter_rules"

	// `# gazelle:dart_test_kind dart_test` overrides the test rule kind in a
	// directory and below (`flutter_test`, `dart_test`, or empty to restore the
	// package default).
	testKindDirective = "dart_test_kind"
)

// flutterSDKPackages are the Flutter SDK packages that `flutter.pub` serves
// under `@<hub>//:<pkg>`. `sky_engine` comes with the toolchain.
var flutterSDKPackages = map[string]bool{
	"flutter":                       true,
	"flutter_test":                  true,
	"flutter_driver":                true,
	"flutter_goldens":               true,
	"flutter_localizations":         true,
	"flutter_web_plugins":           true,
	"fuchsia_remote_debug_protocol": true,
	"integration_test":              true,
}

func flutterRulesEnabled(c *config.Config) bool {
	if c == nil || c.Exts == nil {
		return false
	}
	on, _ := c.Exts[flutterRulesDirective].(bool)
	return on
}

func parseTestKind(value string) (string, bool) {
	v := strings.TrimSpace(value)
	switch v {
	case "", "flutter_test", "dart_test":
		return v, true
	}
	return "", false
}

func testKindOf(c *config.Config, isFlutterPkg bool) string {
	if c != nil && c.Exts != nil {
		if v, _ := c.Exts[testKindDirective].(string); v != "" {
			return v
		}
	}
	if isFlutterPkg {
		return "flutter_test"
	}
	return "dart_test"
}

var errIntegrationDartFound = errors.New("integration_test dart file found")

// hasIntegrationTestDartFiles reports whether dir/integration_test contains
// any .dart file outside nested Dart packages.
func hasIntegrationTestDartFiles(dir string) bool {
	if dir == "" {
		return false
	}
	root := filepath.Join(dir, "integration_test")
	info, err := os.Stat(root)
	if err != nil || !info.IsDir() {
		return false
	}
	err = filepath.WalkDir(root, func(p string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return nil
		}
		if d.IsDir() {
			if p != root {
				if _, err := os.Stat(filepath.Join(p, "pubspec.yaml")); err == nil {
					return filepath.SkipDir
				}
			}
			return nil
		}
		if strings.HasSuffix(d.Name(), ".dart") {
			return errIntegrationDartFound
		}
		return nil
	})
	return errors.Is(err, errIntegrationDartFound)
}

func hasIntegrationTestRule(c *config.Config, f *rule.File) bool {
	if f == nil {
		return false
	}
	for _, r := range f.Rules {
		if hasKind(c, r, "flutter_integration_test") {
			return true
		}
	}
	return false
}

func maybeWarnIntegrationTests(args language.GenerateArgs, isFlutterPkg bool) {
	if isFlutterPkg && hasIntegrationTestDartFiles(args.Dir) && !hasIntegrationTestRule(args.Config, args.File) {
		log.Printf("dart: %s: skipping integration_test/ files; declare flutter_integration_test targets manually", rootLabel(args.Rel))
	}
}

func oppositeTestKind(kind string) string {
	switch kind {
	case "flutter_test":
		return "dart_test"
	case "dart_test":
		return "flutter_test"
	default:
		return ""
	}
}

// transitionRules finds existing rules of otherKind matching the target about
// to be emitted. When any matching rule carries `# keep`, skip is true so the
// caller does not emit a conflicting rule of the new kind.
func transitionRules(c *config.Config, f *rule.File, otherKind string, matches func(*rule.Rule) bool) (skip bool, empty []*rule.Rule) {
	if f == nil || otherKind == "" {
		return false, nil
	}
	for _, old := range f.Rules {
		if hasKind(c, old, otherKind) && matches(old) {
			if old.ShouldKeep() {
				skip = true
				continue
			}
			empty = append(empty, rule.NewRule(otherKind, old.Name()))
		}
	}
	return skip, empty
}

// isFlutterPubspec reports whether `pubspec.yaml` in dir declares
// `flutter: sdk: flutter` under `dependencies:`.
func isFlutterPubspec(dir string) bool {
	data, err := os.ReadFile(filepath.Join(dir, "pubspec.yaml"))
	if err != nil {
		return false
	}
	return pubspecHasFlutterDep(string(data))
}

func pubspecHasFlutterDep(src string) bool {
	inDeps := false
	depsIndent := -1
	inFlutter := false
	flutterIndent := -1
	flutterChildIndent := -1

	for _, raw := range strings.Split(src, "\n") {
		cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
		trimmed := strings.TrimSpace(cleaned)
		if trimmed == "" {
			continue
		}
		indent := len(cleaned) - len(strings.TrimLeft(cleaned, " \t"))
		if indent == 0 {
			inDeps = false
			depsIndent = -1
			inFlutter = false
			flutterIndent = -1
			flutterChildIndent = -1
			key, val, ok := splitYamlKeyValue(trimmed)
			if ok && key == "dependencies" {
				if val != "" {
					return flowHasFlutterSDK(val)
				}
				inDeps = true
			}
			continue
		}
		if !inDeps {
			continue
		}
		if depsIndent == -1 {
			depsIndent = indent
		}
		if indent < depsIndent {
			inDeps = false
			inFlutter = false
			flutterChildIndent = -1
			continue
		}
		if indent == depsIndent {
			inFlutter = false
			flutterChildIndent = -1
			key, val, ok := splitYamlKeyValue(trimmed)
			if ok && key == "flutter" {
				if val != "" {
					if flowFlutterHasSDK(val) {
						return true
					}
				} else {
					inFlutter = true
					flutterIndent = indent
				}
			}
			continue
		}
		if inFlutter && indent > flutterIndent {
			if flutterChildIndent == -1 {
				flutterChildIndent = indent
			}
			if indent < flutterChildIndent {
				inFlutter = false
				flutterChildIndent = -1
				continue
			}
			if indent == flutterChildIndent {
				key, val, ok := splitYamlKeyValue(trimmed)
				if ok && key == "sdk" && unquoteYaml(val) == "flutter" {
					return true
				}
			}
		}
	}
	return false
}

func splitYamlKeyValue(s string) (key, val string, ok bool) {
	inSingle, inDouble := false, false
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\'' && !inDouble:
			inSingle = !inSingle
		case c == '"' && !inSingle:
			if i == 0 || s[i-1] != '\\' {
				inDouble = !inDouble
			}
		case c == ':' && !inSingle && !inDouble:
			if i+1 < len(s) && s[i+1] != ' ' && s[i+1] != '\t' {
				continue
			}
			k := unquoteYaml(strings.TrimSpace(s[:i]))
			v := strings.TrimSpace(s[i+1:])
			return k, v, k != ""
		}
	}
	return "", "", false
}

func unquoteYaml(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && ((s[0] == '"' && s[len(s)-1] == '"') || (s[0] == '\'' && s[len(s)-1] == '\'')) {
		return s[1 : len(s)-1]
	}
	return s
}

func flowHasFlutterSDK(s string) bool {
	m := parseFlowMapping(s)
	v, ok := m["flutter"]
	return ok && flowFlutterHasSDK(v)
}

func flowFlutterHasSDK(s string) bool {
	m := parseFlowMapping(s)
	return unquoteYaml(m["sdk"]) == "flutter"
}

// parseFlowMapping parses a single YAML flow mapping `{k: v, ...}` into
// unquoted keys and trimmed raw values.
func parseFlowMapping(s string) map[string]string {
	s = strings.TrimSpace(s)
	if len(s) < 2 || s[0] != '{' || s[len(s)-1] != '}' {
		return nil
	}
	inner := s[1 : len(s)-1]
	out := map[string]string{}
	depth := 0
	inSingle, inDouble := false, false
	start := 0
	flush := func(end int) {
		entry := strings.TrimSpace(inner[start:end])
		if k, v, ok := splitYamlKeyValue(entry); ok {
			out[k] = v
		}
	}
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
			flush(i)
			start = i + 1
		}
	}
	flush(len(inner))
	return out
}

// l10nGeneratedFiles returns the package-relative paths generated by
// `flutter_gen_l10n` when `l10n.yaml` is present in dir, matching
// rules_flutter's `flutter_l10n_repo.bzl`.
func l10nGeneratedFiles(dir string) map[string]bool {
	data, err := os.ReadFile(filepath.Join(dir, "l10n.yaml"))
	if err != nil {
		return nil
	}
	opts := map[string]string{}
	for _, raw := range strings.Split(string(data), "\n") {
		cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
		if cleaned == "" || cleaned[0] == ' ' || cleaned[0] == '\t' {
			continue
		}
		if k, v, ok := splitYamlKeyValue(strings.TrimSpace(cleaned)); ok && v != "" {
			opts[k] = unquoteYaml(v)
		}
	}

	arbDir := "lib/l10n"
	if v, ok := opts["arb-dir"]; ok {
		norm, ok := normL10nPath(v)
		if !ok {
			return nil
		}
		arbDir = norm
	}
	outputDir := arbDir
	if v, ok := opts["output-dir"]; ok {
		norm, ok := normL10nPath(v)
		if !ok {
			return nil
		}
		outputDir = norm
	}
	outputFile := "app_localizations.dart"
	if v, ok := opts["output-localization-file"]; ok {
		norm, ok := normL10nPath(v)
		if !ok || norm == "" {
			return nil
		}
		outputFile = norm
	}

	outPrefix := ""
	if outputDir != "" {
		outPrefix = outputDir + "/"
	}
	outs := map[string]bool{
		outPrefix + outputFile: true,
	}
	if v, ok := opts["untranslated-messages-file"]; ok && v != "" {
		if norm, ok := normL10nPath(v); ok && norm != "" {
			outs[norm] = true
		}
	}

	base := path.Base(outputFile)
	stem, ext, hasDot := strings.Cut(base, ".")
	if stem != "" && hasDot && ext != "" {
		arbPath := filepath.Join(dir, filepath.FromSlash(arbDir))
		if entries, err := os.ReadDir(arbPath); err == nil {
			for _, e := range entries {
				if e.IsDir() || !isArbFilename(e.Name()) {
					continue
				}
				lang := arbLanguage(filepath.Join(arbPath, e.Name()), e.Name())
				if lang != "" {
					outs[outPrefix+stem+"_"+lang+"."+ext] = true
				}
			}
		}
	}
	return outs
}

func normL10nPath(p string) (string, bool) {
	p = strings.ReplaceAll(p, "\\", "/")
	if strings.HasPrefix(p, "/") || (len(p) >= 2 && p[1] == ':' && ((p[0] >= 'a' && p[0] <= 'z') || (p[0] >= 'A' && p[0] <= 'Z'))) {
		return "", false
	}
	cleaned := path.Clean(p)
	if cleaned == "." {
		return "", true
	}
	if cleaned == ".." || strings.HasPrefix(cleaned, "../") {
		return "", false
	}
	return cleaned, true
}

func isArbFilename(name string) bool {
	if !strings.HasSuffix(name, ".arb") || len(name) <= 4 {
		return false
	}
	c := name[len(name)-5]
	return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

func arbLanguage(fullPath, filename string) string {
	if data, err := os.ReadFile(fullPath); err == nil {
		var obj map[string]interface{}
		if json.Unmarshal(data, &obj) == nil {
			if locale, ok := obj["@@locale"].(string); ok && locale != "" {
				return strings.SplitN(locale, "_", 2)[0]
			}
		} else {
			for _, raw := range strings.Split(string(data), "\n") {
				cleaned := stripYamlComment(strings.TrimRight(raw, "\r"))
				if k, v, ok := splitYamlKeyValue(strings.TrimSpace(cleaned)); ok && k == "@@locale" {
					if locale := unquoteYaml(v); locale != "" {
						return strings.SplitN(locale, "_", 2)[0]
					}
				}
			}
		}
	}
	return languageOfArbName(strings.TrimSuffix(filename, ".arb"))
}

// languageOfArbName mirrors `_language_of_name` in rules_flutter's
// `flutter_l10n_repo.bzl`.
func languageOfArbName(stem string) string {
	tokens := strings.Split(strings.ReplaceAll(stem, "-", "_"), "_")
	for i, t := range tokens {
		low := strings.ToLower(t)
		isLang := (len(t) == 2 && isASCIIAlpha(t)) || low == "fil" || low == "gsw"
		if isLang && followsLanguage(tokens[i+1:]) {
			return low
		}
	}
	return ""
}

func followsLanguage(tokens []string) bool {
	i := 0
	if i < len(tokens) && len(tokens[i]) == 4 && isASCIIAlpha(tokens[i]) {
		i++
	}
	if i < len(tokens) && ((len(tokens[i]) == 2 && isASCIIAlpha(tokens[i])) || (len(tokens[i]) == 3 && isASCIIDigit(tokens[i]))) {
		i++
	}
	for _, t := range tokens[i:] {
		if !isASCIIAlnum(t) {
			return false
		}
		if !((len(t) >= 5 && len(t) <= 8) || (len(t) == 4 && t[0] >= '0' && t[0] <= '9')) {
			return false
		}
	}
	return true
}

func isASCIIAlpha(s string) bool {
	for i := 0; i < len(s); i++ {
		if !((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z')) {
			return false
		}
	}
	return len(s) > 0
}

func isASCIIDigit(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return len(s) > 0
}

func isASCIIAlnum(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
			return false
		}
	}
	return len(s) > 0
}
