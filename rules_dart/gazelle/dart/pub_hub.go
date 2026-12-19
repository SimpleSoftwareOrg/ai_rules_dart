package dart

// The pub hub: the repository of a `pub.from_lock` (or rules_flutter's
// `flutter.pub`) that holds every package of a lock, as `@<hub>//:<package>`.
// Gazelle writes a pub package's label with it, and reads the hub's builder
// facts for code generation (build_runner.go).
//
// `# gazelle:dart_pub_deps_repo <hub>` names it; set empty, it writes one
// repository per package (`@path`), for packages declared one by one with
// `pub.package`. Without the directive Gazelle reads the `use_repo` lines of
// the root `MODULE.bazel`: the hub is `pub_deps` when that is one of them,
// else the only one. With no hub the labels stay one repository per package,
// as before hubs had a default; with several and none `pub_deps`, too, and
// Gazelle warns once, naming the hubs and the two ways to choose.

import (
	"fmt"
	"log"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
)

const (
	pubDepsRepoDirective = "dart_pub_deps_repo"
	defaultHub           = "pub_deps"
)

// hubChoice is the hub of one value of the directive.
type hubChoice struct {
	// hub is the repository of the labels; "" for one repository per package.
	hub string
	// perPackage is true when the directive asks for one repository per
	// package (set empty), rather than no hub being found.
	perPackage bool
	// note is a warning to print before the first label is written, or "".
	note    string
	printed bool
}

// pubHubDirective returns the value of `# gazelle:dart_pub_deps_repo` for
// the directory and whether a directive sets it.
func pubHubDirective(c *config.Config) (string, bool) {
	if c.Exts == nil {
		return "", false
	}
	v, ok := c.Exts[pubDepsRepoDirective].(string)
	return strings.TrimSpace(v), ok
}

// pubHub returns the hub of the directory's pub labels: see the top of this
// file. Each value of the directive is checked once a run.
func (d *dartLang) pubHub(c *config.Config) *hubChoice {
	name, set := pubHubDirective(c)
	key := name
	if !set {
		// A directive cannot set a name with a space.
		key = " default"
	}
	if hc, ok := d.hubs[key]; ok {
		return hc
	}
	if d.hubs == nil {
		d.hubs = map[string]*hubChoice{}
	}
	if d.module == nil {
		d.module = readModuleHubs(c.RepoRoot)
	}
	hc := chooseHub(name, set, d.module)
	d.hubs[key] = hc
	return hc
}

// pubLabel returns the label of the pub package pkg, printing the hub's note
// the first time.
func (d *dartLang) pubLabel(c *config.Config, pkg string) label.Label {
	hc := d.pubHub(c)
	if hc.note != "" && !hc.printed {
		hc.printed = true
		log.Print(hc.note)
	}
	if hc.hub == "" {
		return label.New(pkg, "", pkg)
	}
	return label.New(hc.hub, "", pkg)
}

// pubLabelFor returns the label of pub package pkg for an import set,
// preferring the workspace's single `flutter.pub` hub for Flutter packages and
// Flutter SDK packages when `# gazelle:dart_pub_deps_repo` is unset.
func (d *dartLang) pubLabelFor(c *config.Config, is *importSet, pkg string) label.Label {
	if _, set := pubHubDirective(c); !set && (is.preferFlutterHub || flutterSDKPackages[pkg]) {
		if d.module == nil {
			d.module = readModuleHubs(c.RepoRoot)
		}
		if len(d.module.flutterHubs) == 1 {
			return label.New(d.module.flutterHubs[0], "", pkg)
		}
	}
	return d.pubLabel(c, pkg)
}

func chooseHub(name string, set bool, m *moduleHubs) *hubChoice {
	switch {
	case set && name == "":
		return &hubChoice{perPackage: true}
	case set:
		return &hubChoice{hub: name}
	case m.has(defaultHub):
		return &hubChoice{hub: defaultHub}
	case len(m.hubs) == 1:
		return &hubChoice{hub: m.hubs[0]}
	case len(m.hubs) == 0:
		return &hubChoice{}
	}
	return &hubChoice{note: fmt.Sprintf(
		"dart: MODULE.bazel brings in several pub hubs (@%s) and none is %q, so pub packages get one "+
			"repository each (@path). Choose in the root BUILD file: `# gazelle:%s <hub>` for the hub's "+
			"labels (@<hub>//:path), or `# gazelle:%s` set empty to keep @path.",
		strings.Join(m.hubs, ", @"), defaultHub, pubDepsRepoDirective, pubDepsRepoDirective)}
}

// moduleHubs is what Gazelle knows of the pub hubs of the root module.
type moduleHubs struct {
	// hubs are the names `use_repo` gives the hubs, sorted.
	hubs []string
	// flutterHubs are the names `use_repo` gives `flutter.pub` hubs, sorted.
	flutterHubs []string
}

func (m *moduleHubs) has(hub string) bool {
	for _, h := range m.hubs {
		if h == hub {
			return true
		}
	}
	return false
}

// The extensions that make pub hubs, by the end of their .bzl label and
// their name, and the tag that names a hub.
var hubExtensions = []struct {
	bzlSuffix, name, tag string
	flutter              bool
}{
	{"dart/pub:extensions.bzl", "pub", "from_lock", false},
	{"flutter:extensions.bzl", "flutter", "pub", true},
}

// readModuleHubs reads the root MODULE.bazel and the files it includes. A
// file it cannot read or parse counts as none.
func readModuleHubs(repoRoot string) *moduleHubs {
	m := &moduleHubs{}
	if repoRoot == "" {
		return m
	}
	seen := map[string]bool{}
	todo := []string{"MODULE.bazel"}
	hubs := map[string]bool{}
	flutterHubs := map[string]bool{}
	for len(todo) > 0 {
		rel := todo[0]
		todo = todo[1:]
		if seen[rel] {
			continue
		}
		seen[rel] = true
		data, err := os.ReadFile(filepath.Join(repoRoot, filepath.FromSlash(rel)))
		if err != nil {
			continue
		}
		names, flutterNames, includes := moduleSegmentHubDetails(string(data))
		for _, n := range names {
			hubs[n] = true
		}
		for _, n := range flutterNames {
			flutterHubs[n] = true
		}
		for _, inc := range includes {
			// include("//pkg:file.MODULE.bazel") of the main repository.
			if l, err := label.Parse(inc); err == nil && l.Repo == "" {
				todo = append(todo, path.Join(l.Pkg, l.Name))
			}
		}
	}
	for h := range hubs {
		m.hubs = append(m.hubs, h)
	}
	sort.Strings(m.hubs)
	for h := range flutterHubs {
		m.flutterHubs = append(m.flutterHubs, h)
	}
	sort.Strings(m.flutterHubs)
	return m
}

// moduleSegmentHubs returns the hubs one MODULE.bazel file brings in and the
// labels it includes. A hub is a `use_repo` name of a hub extension whose
// repository a hub tag of the same extension in the file names, through any
// proxy of it; each file has its own proxies.
func moduleSegmentHubs(src string) (hubs, includes []string) {
	hubs, _, includes = moduleSegmentHubDetails(src)
	return hubs, includes
}

func moduleSegmentHubDetails(src string) (hubs, flutterHubs, includes []string) {
	toks := starlarkTokens(src)
	proxies := map[string]int{} // proxy -> index in hubExtensions
	tagged := map[string]bool{} // extension index + "\x00" + repository
	type repo struct {
		ext            int
		apparent, name string
	}
	var repos []repo
	at := func(j int, kind tokKind, text string) bool {
		return j < len(toks) && toks[j].kind == kind && (text == "" || toks[j].text == text)
	}
	for i := 0; i < len(toks); {
		t := toks[i]
		if t.depth != 0 || t.kind != tokIdent {
			i++
			continue
		}
		switch {
		case at(i+1, tokPunct, "=") && at(i+2, tokIdent, "use_extension") && at(i+3, tokPunct, "("):
			args, next := callArgs(toks, i+3)
			delete(proxies, t.text)
			if len(args) >= 2 && args[0].isString && args[1].isString {
				for e, ext := range hubExtensions {
					if strings.HasSuffix(args[0].value, ext.bzlSuffix) && args[1].value == ext.name {
						proxies[t.text] = e
					}
				}
			}
			i = next
		case at(i+1, tokPunct, ".") && at(i+2, tokIdent, "") && at(i+3, tokPunct, "("):
			args, next := callArgs(toks, i+3)
			if e, ok := proxies[t.text]; ok && toks[i+2].text == hubExtensions[e].tag {
				for _, a := range args {
					if a.key == "name" && a.isString {
						tagged[fmt.Sprint(e)+"\x00"+a.value] = true
					}
				}
			}
			i = next
		case (t.text == "use_repo" || t.text == "include") && at(i+1, tokPunct, "("):
			args, next := callArgs(toks, i+1)
			if t.text == "include" {
				if len(args) == 1 && args[0].isString {
					includes = append(includes, args[0].value)
				}
			} else if len(args) > 0 && args[0].key == "" && !args[0].isString {
				if e, ok := proxies[args[0].value]; ok {
					for _, a := range args[1:] {
						switch {
						case a.key == "" && a.isString:
							repos = append(repos, repo{e, a.value, a.value})
						case a.key != "" && a.isString:
							repos = append(repos, repo{e, a.key, a.value})
						}
					}
				}
			}
			i = next
		default:
			i++
		}
	}
	for _, r := range repos {
		if tagged[fmt.Sprint(r.ext)+"\x00"+r.name] {
			hubs = append(hubs, r.apparent)
			if hubExtensions[r.ext].flutter {
				flutterHubs = append(flutterHubs, r.apparent)
			}
		}
	}
	return hubs, flutterHubs, includes
}

type tokKind int

const (
	tokIdent tokKind = iota
	tokString
	tokPunct
	tokOther
)

type token struct {
	kind tokKind
	// text is the identifier, the punctuation, or the value of a string.
	text string
	// depth is the number of brackets open before the token.
	depth int
}

// starlarkTokens splits Starlark source into the tokens the reading of a
// MODULE.bazel needs. Strings with escapes keep their text as written,
// which no name of a repository has.
func starlarkTokens(src string) []token {
	var toks []token
	depth := 0
	for i := 0; i < len(src); {
		c := src[i]
		switch {
		case c == '#':
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\\':
			i++
		case c == '"' || c == '\'' ||
			((c == 'r' || c == 'b') && i+1 < len(src) && (src[i+1] == '"' || src[i+1] == '\'')):
			if c == 'r' || c == 'b' {
				i++
			}
			q := string(src[i])
			if strings.HasPrefix(src[i:], q+q+q) {
				q = q + q + q
			}
			start := i + len(q)
			end := start
			for end < len(src) && !strings.HasPrefix(src[end:], q) {
				if src[end] == '\\' {
					end++
				}
				end++
			}
			if end > len(src) {
				end = len(src)
			}
			toks = append(toks, token{tokString, src[start:end], depth})
			i = end + len(q)
		case c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z':
			j := i
			for j < len(src) && (src[j] == '_' || src[j] >= 'a' && src[j] <= 'z' ||
				src[j] >= 'A' && src[j] <= 'Z' || src[j] >= '0' && src[j] <= '9') {
				j++
			}
			toks = append(toks, token{tokIdent, src[i:j], depth})
			i = j
		case c == '(' || c == '[' || c == '{':
			toks = append(toks, token{tokPunct, string(c), depth})
			depth++
			i++
		case c == ')' || c == ']' || c == '}':
			if depth > 0 {
				depth--
			}
			toks = append(toks, token{tokPunct, string(c), depth})
			i++
		case c == '=' && i+1 < len(src) && src[i+1] == '=':
			toks = append(toks, token{tokOther, "==", depth})
			i += 2
		case c == '=' || c == ',' || c == '.':
			toks = append(toks, token{tokPunct, string(c), depth})
			i++
		default:
			toks = append(toks, token{tokOther, string(c), depth})
			i++
		}
	}
	return toks
}

// callArg is one argument of a call: `"x"`, `name`, `key = "x"` or `key = name`.
// Any other argument has an empty value.
type callArg struct {
	key      string
	value    string
	isString bool
}

// callArgs reads the arguments of the call whose `(` is toks[open], and
// returns them with the index after its `)`.
func callArgs(toks []token, open int) ([]callArg, int) {
	depth := toks[open].depth + 1
	var args []callArg
	var cur []token
	flush := func() {
		var a callArg
		item := cur
		if len(item) >= 2 && item[0].kind == tokIdent && item[1].kind == tokPunct && item[1].text == "=" {
			a.key = item[0].text
			item = item[2:]
		}
		if len(item) == 1 && (item[0].kind == tokString || item[0].kind == tokIdent) {
			a.value = item[0].text
			a.isString = item[0].kind == tokString
		}
		if len(cur) > 0 {
			args = append(args, a)
		}
		cur = nil
	}
	i := open + 1
	for ; i < len(toks); i++ {
		t := toks[i]
		if t.depth < depth {
			// The closing bracket.
			flush()
			return args, i + 1
		}
		if t.depth == depth && t.kind == tokPunct && t.text == "," {
			flush()
			continue
		}
		cur = append(cur, t)
	}
	flush()
	return args, i
}
