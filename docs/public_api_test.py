#!/usr/bin/env python3
"""Keeps docs/public-api.md equal to the public API in the code.

docs/API-STABILITY.md says what is public. This file reads the code of both
modules and writes the list that rule gives, so the list is never written by
hand and never falls behind:

- every `.bzl` file whose load visibility is public (`visibility("public")` or
  none), outside the folders that are never public (`private`, `internal`,
  `tests`, `e2e`, a module's `docs` and `tools` but for the tools users run,
  ...), with each name it exports and what that name is (rule, macro,
  provider, module extension, ...);
- for a rule, a repository rule, an aspect and a module extension's tag: its
  attributes; for a macro: its parameters, and the attributes of the rule it
  passes `**kwargs` to; for a provider: its fields;
- every target of a public package with `//visibility:public` (flags, config
  settings, toolchain types, runnable targets, `exports_files`);
- the build features a rule reads (`"name" in ctx.features` or
  `ctx.disabled_features`, also through a constant), which a user turns on or
  off with `--features` or `package(features = ...)`;
- the Gazelle directives of the Dart Gazelle plugin.

A name, attribute or field whose doc text starts with "Experimental",
"Deprecated" or "Beta" (a flag: its comment) is marked so in the list.

docs/public_api_notes.json adds what the code cannot say: a pull request that
is open and will remove, rename or deprecate an entry, or add one. A note on an
entry that is not in the list (or, for an addition, one that already is) fails
this test, so the notes cannot go stale either.

Run from the repository root:

    python3 -I docs/public_api_test.py           # the test (the `public-api-list` hook)
    python3 -I docs/public_api_test.py --update  # rewrite docs/public-api.md and <module>/docs/api.txt

`--update` also writes rules_dart/docs/api.txt and rules_flutter/docs/api.txt,
the API as one line per item that docs/api_release_check.py compares with the
last release: their `@` lines come from `bazel run //docs:api_test -- --write=PATH`
in each module (the doc extracts), their `flag` lines from this parser, and
their hand-written `output_group` lines are kept.

A pull request that adds, removes or renames a public name, attribute, field,
flag or directive fails the test until it runs `--update` and commits the new
list; the diff of docs/public-api.md is then the API change for review.
Standard library only; Starlark is parsed with Python's `ast`, which reads
every `.bzl` and BUILD file of this repository.
"""

import ast
import json
import os
import re
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

LIST = "docs/public-api.md"
PAGE = "docs/API-STABILITY.md"
NOTES = "docs/public_api_notes.json"
MODULES = ("rules_dart", "rules_flutter")
GAZELLE = "rules_dart/gazelle/dart"

# Folders that hold no public API wherever they are.
NEVER_PUBLIC = {"private", "internal", "tests", "test", "testdata", "e2e", "example", "examples", "references"}
# Top-level folders of a module that hold its own development tools and docs.
MODULE_ONLY = {"ai-docs", "dev", "docs", "lint", "third_party", "tool", "tools"}
# The tools in those folders that users run.
PUBLIC_TOOLS = ("rules_flutter/tools/apple_pin/", "rules_flutter/tools/flutter_dev/", "rules_flutter/tools/swiftpm_pin/")

# The Starlark calls whose result is a named kind of API.
KINDS = {
    "aspect": "aspect",
    "macro": "symbolic macro",
    "module_extension": "module extension",
    "provider": "provider",
    "repository_rule": "repository rule",
    "rule": "rule",
    "struct": "struct",
    "tag_class": "tag class",
    "transition": "transition",
}

STATUS_WORDS = ("experimental", "deprecated", "beta")


def status_of(text):
    """`experimental`, `deprecated`, `beta` or "" from the start of a doc text.

    A provider field's doc may start with its type (`depset[File]: Deprecated. ...`): the word after it counts.
    """
    head = (text or "").lstrip().lstrip("#").lstrip()
    typed = re.match(r"^[\w\[\](), |]{1,40}:\s+", head)
    for candidate in (head, head[typed.end():] if typed else ""):
        for word in STATUS_WORDS:
            if candidate.lower().startswith(word):
                return word
    return ""


# ---------------------------------------------------------------------------
# Reading the tree


def is_public_path(path):
    """Whether a repository-relative path is in a folder that can hold public API."""
    parts = path.split("/")
    if parts[0] not in MODULES or len(parts) < 2:
        return False
    if len(parts) > 2 and parts[1] in MODULE_ONLY and not path.startswith(PUBLIC_TOOLS):
        return False
    return not any(p in NEVER_PUBLIC or p.startswith(".") or p.startswith("bazel-") for p in parts[1:-1])


# Folders whose files no public file loads: not read at all.
NOT_READ = {"e2e", "references", "node_modules"}


def walk(root):
    """Every file of both modules the list is made from: .bzl and BUILD files, the Gazelle plugin's Go files."""
    found = []
    for module in MODULES:
        for dirpath, dirnames, filenames in os.walk(os.path.join(root, module)):
            rel = os.path.relpath(dirpath, root).replace(os.sep, "/")
            # os.walk does not follow links, so the bazel-* output links are not entered. A folder with a
            # MODULE.bazel of its own (rules_dart/tools, rules_dart/dev) is another module.
            dirnames[:] = sorted(
                d
                for d in dirnames
                if not d.startswith((".", "bazel-"))
                and d not in NOT_READ
                and not os.path.isfile(os.path.join(dirpath, d, "MODULE.bazel"))
            )
            for name in filenames:
                path = rel + "/" + name
                # Private .bzl files are read too: a public file loads its rules from them.
                if (name.endswith(".go") and rel == GAZELLE) or name.endswith(".bzl") or name in ("BUILD", "BUILD.bazel"):
                    found.append(path)
    return sorted(found)


class Tree:
    """The files of the repository the list is made from, by repository-relative path."""

    def __init__(self, files):
        self.files = files
        self._parsed = {}

    @classmethod
    def on_disk(cls, root=ROOT):
        files = {}
        for path in walk(root):
            with open(os.path.join(root, path), encoding="utf-8") as f:
                files[path] = f.read()
        return cls(files)

    def parse(self, path):
        if path not in self._parsed:
            text = self.files.get(path)
            self._parsed[path] = ast.parse(text, path) if text is not None else None
        return self._parsed[path]

    def package_of(self, path):
        """The package directory of a file: its nearest folder with a BUILD file."""
        parts = path.split("/")[:-1]
        while len(parts) > 1:
            d = "/".join(parts)
            if d + "/BUILD.bazel" in self.files or d + "/BUILD" in self.files:
                return d
            parts.pop()
        return parts[0]


def label_of(tree, path):
    """`@rules_x//pkg:file.bzl` of a repository-relative path."""
    module = path.split("/")[0]
    pkg = tree.package_of(path)
    return "@%s//%s:%s" % (module, pkg[len(module) + 1:], path[len(pkg) + 1:])


def resolve_load(tree, label, from_path):
    """The repository-relative path a load label names, or None for another repository."""
    module = from_path.split("/")[0]
    for m in MODULES:
        if label.startswith("@%s//" % m):
            module, label = m, label[len(m) + 1:]
    if label.startswith("@"):
        return None
    if label.startswith(":"):
        return tree.package_of(from_path) + "/" + label[1:]
    if not label.startswith("//"):
        return None
    pkg, _, name = label[2:].partition(":")
    if not name:
        name = pkg.split("/")[-1]
    return "/".join(p for p in (module, pkg, name) if p)


# ---------------------------------------------------------------------------
# Starlark values


def call_name(node):
    """`rule` of `rule(...)`, `dicts.add` of `dicts.add(...)`, else ""."""
    if isinstance(node, ast.Call):
        node = node.func
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        inner = call_name(node.value)
        return inner + "." + node.attr if inner else ""
    return ""


def keyword(call, name):
    for kw in call.keywords:
        if kw.arg == name:
            return kw.value
    return None


def first_string(node):
    """The first string literal of a doc expression (`"a" + "b"`, `"...".format()`, a docstring)."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.BinOp):
        return first_string(node.left)
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
        return first_string(node.func.value)
    if isinstance(node, ast.JoinedStr) and node.values:
        return first_string(node.values[0])
    return ""


class Scope:
    """The top-level names of one Starlark file and where each comes from."""

    def __init__(self, tree, path):
        self.tree = tree
        self.path = path
        self.names = {}  # name -> ("load", path or None, label, symbol) | ("assign", node) | ("def", node)
        self.visibility = None
        lines = (tree.files.get(path) or "").splitlines()
        self.is_shim = any(line.strip() == "# public-api: shim" for line in lines[:5])
        shim_below_line = next(
            (i + 1 for i, line in enumerate(lines) if line.strip() == "# public-api: shim-exports-below"),
            None,
        )
        module = tree.parse(path)
        for stmt in module.body if module else []:
            if shim_below_line is not None and stmt.lineno > shim_below_line:
                continue
            if isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Call):
                name = call_name(stmt.value)
                if name == "load" and stmt.value.args:
                    label = stmt.value.args[0].value
                    target = resolve_load(tree, label, path)
                    for arg in stmt.value.args[1:]:
                        self.names[arg.value] = ("load", target, label, arg.value)
                    for kw in stmt.value.keywords:
                        self.names[kw.arg] = ("load", target, label, kw.value.value)
                elif name == "visibility" and stmt.value.args:
                    self.visibility = ast.literal_eval(stmt.value.args[0])
            elif isinstance(stmt, ast.FunctionDef):
                self.names[stmt.name] = ("def", stmt)
            elif isinstance(stmt, ast.Assign) and len(stmt.targets) == 1:
                target = stmt.targets[0]
                if isinstance(target, ast.Name):
                    self.names[target.id] = ("assign", stmt.value)
                elif isinstance(target, ast.Tuple):
                    # `Info, _new_info = provider(init = ...)`: the first name is the provider.
                    for i, elt in enumerate(target.elts):
                        if isinstance(elt, ast.Name):
                            self.names[elt.id] = ("assign", stmt.value) if i == 0 else ("init", stmt.value)

    def is_public_file(self):
        return self.visibility in (None, "public") and not self.is_shim

    def exported(self):
        """The names other files can load: every top-level binding but loads and `_` names."""
        return sorted(n for n, v in self.names.items() if not n.startswith("_") and v[0] != "load")


class Resolver:
    """Follows names through loads and aliases to the call that made them."""

    def __init__(self, tree):
        self.tree = tree
        self._scopes = {}

    def scope(self, path):
        if path not in self._scopes:
            self._scopes[path] = Scope(self.tree, path)
        return self._scopes[path]

    def lookup(self, path, name, depth=0):
        """(path, binding, name) of a name as seen from `path`, through loads and `x = _y` aliases."""
        if depth > 20 or path not in self.tree.files:
            return None
        binding = self.scope(path).names.get(name)
        if binding is None:
            return None
        if binding[0] == "load":
            if binding[1] is None:
                return (path, binding, name)
            return self.lookup(binding[1], binding[3], depth + 1) or (path, binding, name)
        if binding[0] == "assign" and isinstance(binding[1], ast.Name):
            return self.lookup(path, binding[1].id, depth + 1) or (path, binding, name)
        return (path, binding, name)

    def resolve_expr(self, path, node):
        """(path, node) of an expression, following a bare name to what it names."""
        if isinstance(node, ast.Name):
            found = self.lookup(path, node.id)
            if found and found[1][0] == "assign":
                return self.resolve_expr(found[0], found[1][1])
            return (path, None)
        return (path, node)

    def dict_entries(self, path, node, depth=0):
        """({key: (path, value node)}, [what could not be read]) of a dict expression.

        Reads dict literals, names, `|`, `dict()`, `dicts.add()`, a comprehension that keeps some keys of
        another dict, and a call of a function of this repository that returns one of these.
        """
        entries, unread = {}, []
        if depth > 20:
            return entries, ["(too deep)"]
        path, resolved = self.resolve_expr(path, node)
        if resolved is None:
            return entries, ["`%s`" % ast.unparse(node)]
        node = resolved

        def merge(sub_path, sub_node):
            sub, missing = self.dict_entries(sub_path, sub_node, depth + 1)
            entries.update(sub)
            unread.extend(missing)

        if isinstance(node, ast.Dict):
            for key, value in zip(node.keys, node.values):
                if key is None:
                    merge(path, value)
                elif isinstance(key, ast.Constant) and isinstance(key.value, str):
                    entries[key.value] = (path, value)
                else:
                    unread.append("`%s`" % ast.unparse(key))
        elif isinstance(node, ast.BinOp) and isinstance(node.op, (ast.BitOr, ast.Add)):
            merge(path, node.left)
            merge(path, node.right)
        elif isinstance(node, ast.Call) and call_name(node) in ("dict", "dicts.add"):
            for arg in node.args:
                merge(path, arg)
            for kw in node.keywords:
                if kw.arg is None:
                    merge(path, kw.value)
                else:
                    entries[kw.arg] = (path, kw.value)
        elif isinstance(node, ast.DictComp) and self._kept_keys(path, node) is not None:
            source = node.generators[0].iter.func.value
            sub, missing = self.dict_entries(path, source, depth + 1)
            keep = self._kept_keys(path, node)
            entries.update({k: v for k, v in sub.items() if k in keep})
            unread.extend(missing)
        elif isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and not node.args and not node.keywords:
            found = self.lookup(path, node.func.id)
            returns = [n for n in ast.walk(found[1][1]) if isinstance(n, ast.Return)] if found and found[1][0] == "def" else []
            if len(returns) == 1 and returns[0].value is not None:
                merge(found[0], returns[0].value)
            else:
                unread.append("`%s`" % ast.unparse(node))
        else:
            unread.append("`%s`" % ast.unparse(node) if isinstance(node, ast.Call) else "`%s`" % ast.unparse(node)[:60])
        return entries, unread

    def _kept_keys(self, path, node):
        """The keys `{k: v for k, v in X.items() if k in KEYS}` keeps, or None for another comprehension."""
        if len(node.generators) != 1:
            return None
        gen = node.generators[0]
        it = gen.iter
        if not (isinstance(it, ast.Call) and isinstance(it.func, ast.Attribute) and it.func.attr == "items"):
            return None
        if not (isinstance(gen.target, ast.Tuple) and len(gen.target.elts) == 2 and isinstance(gen.target.elts[0], ast.Name)):
            return None
        key = gen.target.elts[0].id
        if not (isinstance(node.key, ast.Name) and node.key.id == key) or len(gen.ifs) != 1:
            return None
        test = gen.ifs[0]
        if not (
            isinstance(test, ast.Compare)
            and isinstance(test.left, ast.Name)
            and test.left.id == key
            and len(test.ops) == 1
            and isinstance(test.ops[0], ast.In)
        ):
            return None
        keys = self.string_list(path, test.comparators[0])
        return set(keys) if keys is not None else None

    def string_list(self, path, node):
        """The strings of a list expression, or None."""
        path, node = self.resolve_expr(path, node)
        if isinstance(node, (ast.List, ast.Tuple)):
            items = [e.value for e in node.elts if isinstance(e, ast.Constant) and isinstance(e.value, str)]
            return items if len(items) == len(node.elts) else None
        return None


# ---------------------------------------------------------------------------
# Entries


class Entry:
    """One line of the list: an id, its text and its children."""

    def __init__(self, ident, text, status="", children=None, doc=""):
        self.ident = ident
        self.text = text
        self.status = status
        self.children = children or []
        self.doc = doc


def call_attrs(resolver, path, call, depth=0):
    """({attr: (path, node)}, [unread]) of a `rule`, `repository_rule`, `aspect`, `tag_class` or `macro` call."""
    entries, unread = {}, []
    if depth > 10:
        return entries, ["(too deep)"]
    inherit = keyword(call, "inherit_attrs")
    if call_name(call) == "macro" and inherit is not None:
        base_path, base = resolver.resolve_expr(path, inherit)
        if isinstance(base, ast.Call) and call_name(base) in ("rule", "macro"):
            entries, base_unread = call_attrs(resolver, base_path, base, depth + 1)
            unread.extend(base_unread)
        elif not (isinstance(base, ast.Constant) and base.value == "common"):
            unread.append("`%s`" % ast.unparse(inherit))
    attrs_node = keyword(call, "attrs")
    if attrs_node is not None:
        own, own_unread = resolver.dict_entries(path, attrs_node)
        for k, (vp, v) in own.items():
            _, resolved = resolver.resolve_expr(vp, v)
            if isinstance(resolved, ast.Constant) and resolved.value is None:
                entries.pop(k, None)
            else:
                entries[k] = (vp, v)
        unread.extend(own_unread)
    return entries, unread


def attr_entries(resolver, ident, path, call_or_attrs, what="attribute"):
    """The public (no leading `_`) attributes of an `attrs` expression or rule/macro call, with their status."""
    if call_or_attrs is None:
        return []
    if isinstance(call_or_attrs, ast.Call) and call_name(call_or_attrs) in KINDS:
        entries, unread = call_attrs(resolver, path, call_or_attrs)
    else:
        entries, unread = resolver.dict_entries(path, call_or_attrs)
    out = []
    for name in sorted(entries):
        if name.startswith("_"):
            continue
        value_path, value = entries[name]
        value_path, value = resolver.resolve_expr(value_path, value)
        doc = keyword(value, "doc") if isinstance(value, ast.Call) else None
        doc_text = first_string(doc)
        out.append(Entry("%s.%s" % (ident, name), "`%s` (%s)" % (name, what), status_of(doc_text), doc=doc_text))
    if unread:
        out.append(Entry(ident + ".*", "and the %ss of %s (not read here)" % (what, ", ".join(sorted(set(unread))))))
    return out


def docstring_args(fn):
    """{parameter: its text} from the `Args:` section of a def's docstring."""
    doc = ast.get_docstring(fn) or ""
    args, in_args, indent = {}, False, None
    for line in doc.splitlines():
        stripped = line.strip()
        if stripped in ("Args:", "Arguments:"):
            in_args, indent = True, None
            continue
        if not in_args or not stripped:
            continue
        depth = len(line) - len(line.lstrip())
        if depth == 0:
            in_args = False
            continue
        m = re.match(r"^(\*{0,2}\w+)\s*(?:\([^)]*\))?:\s*(.*)$", stripped)
        if m and indent in (None, depth):
            # The first parameter sets the indentation; deeper lines continue a parameter's text.
            indent = depth
            args[m.group(1).lstrip("*")] = m.group(2)
    return args


def forwarded_rule(resolver, path, fn, depth=0):
    """(path, rule call) a macro passes its `**kwargs` to, or None."""
    kwarg = fn.args.kwarg.arg if fn.args.kwarg else None
    if not kwarg or depth > 5:
        return None
    for node in ast.walk(fn):
        if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name):
            continue
        if not any(kw.arg is None and isinstance(kw.value, ast.Name) and kw.value.id == kwarg for kw in node.keywords):
            continue
        found = resolver.lookup(path, node.func.id)
        if not found:
            continue
        target_path, binding, target_name = found
        if binding[0] == "assign" and isinstance(binding[1], ast.Call) and call_name(binding[1]) in ("rule", "macro"):
            return (target_path, binding[1], target_name)
        if binding[0] == "def":
            inner = forwarded_rule(resolver, target_path, binding[1], depth + 1)
            if inner:
                return inner
    return None


def symbol_entry(resolver, file_ident, path, name):
    """The entry of one exported name of a public .bzl file."""
    ident = "%s%%%s" % (file_ident, name)
    found = resolver.lookup(path, name)
    def_path, binding, _ = found
    kind, status, children = "value", "", []
    if binding[0] == "load":
        kind = "alias of `%s%%%s`" % (binding[2], binding[3])
    elif binding[0] == "def":
        fn = binding[1]
        kind = "macro or function"
        status = status_of(ast.get_docstring(fn))
        arg_docs = docstring_args(fn)
        params = [a.arg for a in fn.args.posonlyargs + fn.args.args + fn.args.kwonlyargs]
        if fn.args.vararg:
            params.append("*" + fn.args.vararg.arg)
        for p in params:
            if not p.lstrip("*").startswith("_"):
                children.append(Entry("%s.%s" % (ident, p.lstrip("*")), "`%s` (parameter)" % p, status_of(arg_docs.get(p.lstrip("*")))))
        if fn.args.kwarg:
            rule = forwarded_rule(resolver, def_path, fn)
            if rule:
                rule_path, call, rule_name = rule
                attrs = [
                    a
                    for a in attr_entries(resolver, ident, rule_path, call)
                    if a.ident[len(ident) + 1:] not in params
                ]
                text = "`**%s`: the other attributes of rule `%s`" % (fn.args.kwarg.arg, rule_name)
                children.append(Entry(ident + ".**", text, children=attrs))
            else:
                children.append(Entry(ident + ".**", "`**%s` (parameter)" % fn.args.kwarg.arg))
    elif binding[0] in ("assign", "init"):
        value = binding[1]
        call = call_name(value) if isinstance(value, ast.Call) else ""
        if call in KINDS:
            kind = KINDS[call]
            status = status_of(first_string(keyword(value, "doc")))
        elif isinstance(value, ast.Call):
            kind = "value (`%s(...)`)" % call if call else "value"
        if binding[0] == "init":
            kind = "provider constructor"
        elif call in ("rule", "repository_rule", "macro"):
            children = attr_entries(resolver, ident, def_path, value)
        elif call == "aspect":
            children = attr_entries(resolver, ident, def_path, keyword(value, "attrs"), "aspect attribute")
        elif call == "tag_class":
            children = attr_entries(resolver, ident, def_path, keyword(value, "attrs"))
        elif call == "provider":
            children = provider_fields(resolver, ident, def_path, keyword(value, "fields"))
        elif call == "module_extension":
            children = extension_tags(resolver, ident, def_path, keyword(value, "tag_classes"))
    return Entry(ident, "`%s` (%s)" % (name, kind), status, children)


def provider_fields(resolver, ident, path, fields):
    if fields is None:
        return []
    names = resolver.string_list(path, fields)
    if names is not None:
        return [Entry("%s.%s" % (ident, n), "`%s` (field)" % n) for n in sorted(names)]
    entries, unread = resolver.dict_entries(path, fields)
    out = [
        Entry("%s.%s" % (ident, n), "`%s` (field)" % n, status_of(first_string(entries[n][1])))
        for n in sorted(entries)
    ]
    if unread:
        out.append(Entry(ident + ".*", "and the fields of %s (not read here)" % ", ".join(sorted(set(unread)))))
    return out


def extension_tags(resolver, ident, path, tag_classes):
    if tag_classes is None:
        return []
    entries, unread = resolver.dict_entries(path, tag_classes)
    out = []
    for tag in sorted(entries):
        tag_path, node = resolver.resolve_expr(*entries[tag])
        tag_ident = "%s.%s" % (ident, tag)
        if isinstance(node, ast.Call) and call_name(node) == "tag_class":
            status = status_of(first_string(keyword(node, "doc")))
            out.append(Entry(tag_ident, "tag `%s`" % tag, status, attr_entries(resolver, tag_ident, tag_path, keyword(node, "attrs"))))
        else:
            out.append(Entry(tag_ident, "tag `%s` (its attributes are not read here)" % tag))
    if unread:
        out.append(Entry(ident + ".*", "and the tags of %s (not read here)" % ", ".join(sorted(set(unread)))))
    return out


def comment_above(text, lineno):
    """The comment block right above a 1-based line, without the `#`s."""
    lines = text.splitlines()
    i, block = lineno - 2, []
    while i >= 0 and lines[i].lstrip().startswith("#"):
        block.insert(0, lines[i].lstrip()[1:].strip())
        i -= 1
    return " ".join(block)


def is_public_visibility(node):
    try:
        value = ast.literal_eval(node)
    except ValueError:
        return False
    return isinstance(value, (list, tuple)) and "//visibility:public" in value


def public_calls(tree, build_path):
    """(call, kind, status, package label) of each `//visibility:public` call of one BUILD file."""
    module = tree.parse(build_path)
    text = tree.files[build_path]
    pkg = build_path.rsplit("/", 1)[0]
    mod = pkg.split("/")[0]
    prefix = "@%s//%s" % (mod, pkg[len(mod) + 1:])
    default_public = False
    for stmt in module.body:
        if not (isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Call)):
            continue
        call = stmt.value
        kind = call_name(call)
        visibility = keyword(call, "visibility")
        if kind == "package":
            dv = keyword(call, "default_visibility")
            default_public = dv is not None and is_public_visibility(dv)
            continue
        public = is_public_visibility(visibility) if visibility is not None else default_public
        if public:
            yield call, kind, status_of(comment_above(text, stmt.lineno)), prefix


def package_targets(tree, build_path):
    """The `//visibility:public` targets of one BUILD file."""
    out = []
    for call, kind, status, prefix in public_calls(tree, build_path):
        if kind == "exports_files" and call.args:
            try:
                files = ast.literal_eval(call.args[0])
            except ValueError:
                files = []
            for f in files:
                out.append(Entry("%s:%s" % (prefix, f), "`%s:%s` (file)" % (prefix, f), status))
            continue
        name = keyword(call, "name")
        if isinstance(name, ast.Constant) and isinstance(name.value, str):
            label = "%s:%s" % (prefix, name.value)
            out.append(Entry(label, "`%s` (%s)" % (label, kind or "target"), status))
    return out


def gazelle_directives(tree):
    """The directives `KnownDirectives()` of the Dart Gazelle plugin returns."""
    consts = {}
    body = None
    for path in sorted(tree.files):
        if not (path.startswith(GAZELLE + "/") and path.endswith(".go") and not path.endswith("_test.go")):
            continue
        text = tree.files[path]
        for m in re.finditer(r'\b(\w+)\s*=\s*"([^"]*)"', text):
            consts[m.group(1)] = m.group(2)
        m = re.search(r"KnownDirectives\(\)\s*\[\]string\s*\{\s*return\s*\[\]string\{(.*?)\}", text, re.S)
        if m:
            body = m.group(1)
    if body is None:
        return []
    names = []
    for item in re.findall(r'"[^"]*"|\w+', body):
        names.append(item.strip('"') if item.startswith('"') else consts.get(item, item))
    return [Entry("gazelle:" + n, "`# gazelle:%s`" % n) for n in sorted(names)]


# Folders whose rules are tests or fixtures: a feature they read is not one users set.
TEST_DIRS = {"tests", "test", "testdata", "e2e", "example", "examples", "references"}


def _is_feature_set(node):
    """Whether an expression is `<x>.features`, `<x>.disabled_features` or `getattr(<x>, "features", ...)`."""
    if isinstance(node, ast.Attribute):
        return node.attr in ("features", "disabled_features")
    if isinstance(node, ast.Call) and call_name(node) == "getattr" and len(node.args) >= 2:
        name = node.args[1]
        return isinstance(name, ast.Constant) and name.value in ("features", "disabled_features")
    return False


def build_features(tree, resolver, module):
    """The build features the rules of a module read, from every .bzl file outside tests and tools."""
    found = set()
    for path in sorted(tree.files):
        parts = path.split("/")
        if parts[0] != module or not path.endswith(".bzl") or any(p in TEST_DIRS for p in parts[1:-1]):
            continue
        if len(parts) > 2 and parts[1] in MODULE_ONLY:
            continue
        for node in ast.walk(tree.parse(path)):
            if not isinstance(node, ast.Compare) or len(node.ops) != 1 or not isinstance(node.ops[0], (ast.In, ast.NotIn)):
                continue
            if not _is_feature_set(node.comparators[0]):
                continue
            _, value = resolver.resolve_expr(path, node.left)
            if isinstance(value, ast.Constant) and isinstance(value.value, str):
                found.add(value.value)
    return [
        Entry("feature:" + f, "`%s` (feature: `--features=%s` turns it on, `--features=-%s` off)" % (f, f, f))
        for f in sorted(found)
    ]


def public_builds(tree, module):
    """The BUILD files of a module's public packages."""
    return [
        p for p in sorted(tree.files)
        if p.startswith(module + "/") and p.rsplit("/", 1)[-1] in ("BUILD", "BUILD.bazel") and is_public_path(p)
    ]


def collect(tree):
    """{module: [(heading, [entries])]} of the whole public API."""
    resolver = Resolver(tree)
    result = {}
    for module in MODULES:
        sections = []
        bzl = [p for p in sorted(tree.files) if p.startswith(module + "/") and p.endswith(".bzl") and is_public_path(p)]
        for path in bzl:
            scope = resolver.scope(path)
            if not scope.is_public_file():
                continue
            file_ident = label_of(tree, path)
            entries = [symbol_entry(resolver, file_ident, path, n) for n in scope.exported()]
            sections.append(("`%s`" % file_ident, entries))
        targets = []
        for path in public_builds(tree, module):
            targets.extend(package_targets(tree, path))
        sections.append(("Public targets (flags, settings, toolchain types, tools, files)", targets))
        sections.append(("Build features", build_features(tree, resolver, module)))
        if module == "rules_dart":
            sections.append(("Gazelle directives", gazelle_directives(tree)))
        result[module] = sections
    return result


# ---------------------------------------------------------------------------
# Notes and rendering


NOTE_KINDS = {
    # kind: (what the list shows, whether the entry must be in the list while the note is open)
    "remove": ("removal", True),
    "deprecate": ("deprecation", True),
    "change": ("change", True),
    "add": ("addition", False),
}


def load_notes(text):
    """[note] of docs/public_api_notes.json: dicts with `id`, `kind`, `by` (the pull request) and `note`."""
    notes = json.loads(text)["notes"]
    for item in notes:
        if item.get("kind") not in NOTE_KINDS:
            raise ValueError("note %s: kind must be one of %s" % (item.get("id"), ", ".join(sorted(NOTE_KINDS))))
        for key in ("id", "by", "note"):
            if not item.get(key):
                raise ValueError("note %s: needs `%s`" % (item.get("id"), key))
    return notes


def render_notes(notes):
    return json.dumps({"notes": notes}, indent=2, ensure_ascii=False) + "\n"


def statuses(api):
    found = {}

    def visit(entry):
        found[entry.ident] = entry.status
        for child in entry.children:
            visit(child)

    for sections in api.values():
        for _, entries in sections:
            for e in entries:
                visit(e)
    return found


def resolved(note, present):
    """Whether the code already does what the note says a pull request will do."""
    kind, ident = note["kind"], note["id"]
    if kind == "add":
        return ident in present
    if kind == "remove":
        return ident not in present
    if kind == "deprecate":
        return present.get(ident) == "deprecated"
    return False


def check_notes(api, notes):
    """The problems of the notes against the list: a change that is done, a note on an entry that is gone."""
    present = statuses(api)
    problems = []
    for note in notes:
        if resolved(note, present):
            problems.append(
                "%s: the %s that %s makes is in the code now; `python3 -I docs/public_api_test.py --update` drops its note"
                % (note["id"], NOTE_KINDS[note["kind"]][0], note["by"])
            )
        elif NOTE_KINDS[note["kind"]][1] and note["id"] not in present:
            problems.append("%s: not in the API, so its note (%s) has nothing to mark; drop it" % (note["id"], note["by"]))
    return problems


HEADER = """\
# Public API of rules_dart and rules_flutter

<!-- Generated by `python3 -I docs/public_api_test.py --update` from the code. Do not edit by hand. -->

This is the list of names [API-STABILITY.md](API-STABILITY.md) promises, made from the code of this commit by
[`public_api_test.py`](public_api_test.py). A pull request that adds, removes or renames one of them fails that test
until it updates this file, so the diff of this file is the API change of the pull request.

- **experimental**, **beta**, **deprecated**: the entry's doc text (a flag's comment) starts with that word; see
  API-STABILITY.md for what each one allows.
- **pending**: an open pull request changes the entry ([`public_api_notes.json`](public_api_notes.json)).
- Attributes, parameters and fields starting with `_` are not listed: they are not public.
- Not listed, because they are made when a repository is fetched or by a macro: the rules of a pin's repository (such
  as `flutter_android_app` in `@android_model//:defs.bzl`), the targets of the pub hubs, and the targets a macro makes
  beside the one you name (such as `<name>_debug_info`). API-STABILITY.md lists them.
"""


def render(api, notes):
    by_id = {}
    for note in notes:
        by_id.setdefault(note["id"], []).append(note)
    out = [HEADER.rstrip("\n")]

    def line(entry, depth):
        text = "  " * depth + "- " + entry.text
        if entry.status:
            text += " **%s**" % entry.status
        for note in by_id.get(entry.ident, []):
            text += " (**pending %s**, %s: %s)" % (NOTE_KINDS[note["kind"]][0], note["by"], note["note"])
        out.append(text)
        for child in entry.children:
            line(child, depth + 1)

    for module, sections in api.items():
        out.extend(["", "## %s" % module])
        for heading, entries in sections:
            out.extend(["", "### %s" % heading, ""])
            if not entries:
                out.append("(none)")
            for e in entries:
                line(e, 0)
    additions = sorted((n["id"], n["by"], n["note"]) for n in notes if n["kind"] == "add")
    out.extend(["", "## Pending additions", "", "Entries an open pull request adds; each leaves this section when it merges.", ""])
    for ident, by, note in additions:
        out.append("- `%s` (%s: %s)" % (ident, by, note))
    if not additions:
        out.append("(none)")
    return "\n".join(out) + "\n"


def generate(root=ROOT):
    tree = Tree.on_disk(root)
    with open(os.path.join(root, NOTES), encoding="utf-8") as f:
        notes = load_notes(f.read())
    api = collect(tree)
    return api, notes, render(api, notes)


def update(root=ROOT):
    """Rewrites the list, dropping the notes whose change is in the code now. Returns the problems left."""
    api, notes, _ = generate(root)
    present = statuses(api)
    kept = [n for n in notes if not resolved(n, present)]
    for n in notes:
        if n not in kept:
            print("dropped the note on %s: its %s (%s) is in the code now" % (n["id"], NOTE_KINDS[n["kind"]][0], n["by"]))
    if kept != notes:
        with open(os.path.join(root, NOTES), "w", encoding="utf-8") as f:
            f.write(render_notes(kept))
    with open(os.path.join(root, LIST), "w", encoding="utf-8") as f:
        f.write(render(api, kept))
    print("wrote " + LIST)
    return check_notes(api, kept) + update_api_texts(root, Tree.on_disk(root))


# ---------------------------------------------------------------------------
# <module>/docs/api.txt: the API as lines, which docs/api_release_check.py compares with the last release

API_TEXT = "%s/docs/api.txt"
API_TEXT_HEADER = """\
# Public API of {module}, one line per item, without doc text. Written by
#   python3 -I docs/public_api_test.py --update
# at the repository root; edit only the output_group lines by hand.
#
# - Lines starting with `@` come from the doc extracts of //docs, and
#   //docs:api_test checks them: rules with their attributes (type, then
#   default or mandatory), macros and functions with their parameters,
#   providers with their fields, module extensions with their tags. Files in
#   `private` or `internal` folders are left out.
# - `@... <macro> kwarg ...` lines are the attributes a public macro takes
#   through **kwargs, read from the rule it passes them to (this script).
# - `flag` lines are the public flags of the BUILD files, with their defaults.
# - `output_group` lines name the output groups users read, by rule.
#
# A line ending in [experimental], [beta] or [deprecated] has that status
# (docs/API-STABILITY.md). docs/api_release_check.py compares the file with the
# last release tag: a line that goes away or changes needs `!` in the title of
# the commit that removes it, unless it was experimental or beta.
"""
OUTPUT_GROUPS_COMMENT = "# Output groups (by hand): output_group <rule or macro> <group>"
FLAG_KIND = re.compile(r"(_flag|^(bool|int|string|string_list)_setting)$")


def one_line(text):
    return " ".join(text.split())


def flag_lines(tree, module):
    """`flag <label> <kind> default=<value>` of each public flag of a module, sorted."""
    out = []
    for path in public_builds(tree, module):
        text = tree.files[path]
        for call, kind, status, prefix in public_calls(tree, path):
            name = keyword(call, "name")
            if not (kind and FLAG_KIND.search(kind) and isinstance(name, ast.Constant)):
                continue
            line = "flag %s:%s %s" % (prefix, name.value, kind)
            default = keyword(call, "build_setting_default")
            if default is not None:
                line += " default=" + one_line(ast.get_source_segment(text, default))
            out.append(line + (" [%s]" % status if status else ""))
    return sorted(out)


ATTR_TYPES = {
    "bool": "BOOLEAN",
    "int": "INT",
    "int_list": "INT_LIST",
    "label": "LABEL",
    "label_keyed_string_dict": "LABEL_STRING_DICT",
    "label_list": "LABEL_LIST",
    "output": "OUTPUT",
    "output_list": "OUTPUT_LIST",
    "string": "STRING",
    "string_dict": "STRING_DICT",
    "string_keyed_label_dict": "LABEL_DICT_UNARY",
    "string_list": "STRING_LIST",
    "string_list_dict": "STRING_LIST_DICT",
}


def source_value(resolver, path, node):
    """The source text of an expression on one line; a name that is a constant gives its value instead."""
    seen = 0
    while isinstance(node, ast.Name) and seen < 5:
        found = resolver.lookup(path, node.id)
        if not (found and found[1][0] == "assign"):
            break
        path, node, seen = found[0], found[1][1], seen + 1
    return one_line(ast.get_source_segment(resolver.tree.files[path], node) or ast.unparse(node))


def kwarg_lines(tree, module):
    """The attributes a public macro takes through `**kwargs`, from the rule it passes them to (#974's resolver).

    `<file> <macro> kwarg <attribute> <TYPE> default=<source>|mandatory [status]`: the extracts do not have them,
    since the rule is private (often with a `_` name, which no extract lists). An attribute the macro names as a
    parameter is its `param` line instead.
    """
    resolver = Resolver(tree)
    out = []
    for path in sorted(tree.files):
        if not (path.startswith(module + "/") and path.endswith(".bzl") and is_public_path(path)):
            continue
        scope = resolver.scope(path)
        if not scope.is_public_file():
            continue
        for name in scope.exported():
            found = resolver.lookup(path, name)
            if not found or found[1][0] != "def" or not found[1][1].args.kwarg:
                continue
            fn = found[1][1]
            rule = forwarded_rule(resolver, found[0], fn)
            if not rule:
                continue
            params = {a.arg for a in fn.args.posonlyargs + fn.args.args + fn.args.kwonlyargs}
            macro_status = status_of(ast.get_docstring(fn))
            prefix = "%s %s kwarg " % (label_of(tree, path), name)
            entries, unread = call_attrs(resolver, rule[0], rule[1])
            for attr in sorted(entries):
                if attr.startswith("_") or attr in params:
                    continue
                value_path, value = resolver.resolve_expr(*entries[attr])
                if not isinstance(value, ast.Call):
                    out.append(prefix + attr + " UNKNOWN")
                    continue
                kind = ATTR_TYPES.get(call_name(value).rsplit(".", 1)[-1], "UNKNOWN")
                mandatory = keyword(value, "mandatory")
                default = keyword(value, "default")
                if isinstance(mandatory, ast.Constant) and mandatory.value is True:
                    shape = "mandatory"
                elif default is not None:
                    shape = "default=" + source_value(resolver, value_path, default)
                else:
                    shape = "default=(none)"
                status = macro_status or status_of(first_string(keyword(value, "doc")))
                out.append(prefix + "%s %s %s" % (attr, kind, shape) + (" [%s]" % status if status else ""))
            for expr in sorted(set(unread)):
                out.append(prefix + "* UNREAD " + one_line(expr))
    return sorted(out)


def is_kwarg_line(line):
    words = line.split(" ")
    return line.startswith("@") and len(words) > 2 and words[2] == "kwarg"


def parse_api_text(text):
    """{"@": [...], "flag": [...], "output_group": [...], "other": [...]} of an api.txt; comments and blank lines dropped."""
    parts = {"@": [], "flag": [], "output_group": [], "other": []}
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        key = "@" if line.startswith("@") else line.split(" ", 1)[0]
        parts[key if key in parts else "other"].append(line)
    return parts


def render_api_text(module, extract, flags, groups, kwargs=None):
    """The file; `extract` may hold kwarg lines already, `kwargs` replaces them when given."""
    if kwargs is not None:
        extract = [l for l in extract if not is_kwarg_line(l)] + list(kwargs)
    return "%s\n%s\n\n%s\n\n%s\n%s\n" % (
        API_TEXT_HEADER.format(module=module),
        "\n".join(sorted(set(extract))),
        "\n".join(flags),
        OUTPUT_GROUPS_COMMENT,
        "\n".join(sorted(set(groups))),
    )


def output_group_names(tree, module):
    """The groups a module's .bzl files return: the keywords of `OutputGroupInfo(...)` calls, and in a file
    that calls it with `**groups`, the string keys it assigns (`groups["x"] = ...`) or writes in a dict."""
    names = set()
    for path in tree.files:
        if not (path.startswith(module + "/") and path.endswith(".bzl")):
            continue
        nodes = list(ast.walk(tree.parse(path)))
        calls = [n for n in nodes if isinstance(n, ast.Call) and call_name(n) == "OutputGroupInfo"]
        for call in calls:
            names.update(k.arg for k in call.keywords if k.arg)
        if any(k.arg is None for call in calls for k in call.keywords):
            for n in nodes:
                if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Subscript):
                    key = n.targets[0].slice
                    if isinstance(key, ast.Constant) and isinstance(key.value, str):
                        names.add(key.value)
                elif isinstance(n, ast.Dict):
                    names.update(k.value for k in n.keys if isinstance(k, ast.Constant) and isinstance(k.value, str))
    return names


def output_group_problems(tree, module, parts):
    """What is wrong with the output_group lines of an api.txt: an unknown symbol, or a group no rule returns."""
    symbols = set()
    for line in parts["@"]:
        words = line.split(" ")
        if len(words) >= 3 and not words[2].startswith("["):
            symbols.add(words[1])
    groups = output_group_names(tree, module)
    problems = []
    for line in parts["output_group"]:
        words = line.split(" ")
        if len(words) != 3:
            problems.append("%s: `%s` is not `output_group <rule or macro> <group>`" % (API_TEXT % module, line))
            continue
        if words[1] not in symbols:
            problems.append("%s: `%s` names %s, which no `@` line lists" % (API_TEXT % module, line, words[1]))
        if words[2] not in groups:
            problems.append("%s: `%s` names group %s, which no OutputGroupInfo of %s returns" % (API_TEXT % module, line, words[2], module))
    return problems + ["%s: `%s` is no known kind of line" % (API_TEXT % module, l) for l in parts["other"]]


def bazel_extract_lines(root, module):
    """The `@` lines, from `bazel run //docs:api_test -- --write=PATH` in the module."""
    import subprocess
    import tempfile

    fd, path = tempfile.mkstemp(suffix=".api.txt")
    os.close(fd)
    try:
        subprocess.run(["bazel", "run", "//docs:api_test", "--", "--write=" + path], cwd=os.path.join(root, module), check=True)
        with open(path, encoding="utf-8") as f:
            return parse_api_text(f.read())["@"]
    finally:
        os.unlink(path)


def update_api_texts(root, tree):
    """Writes <module>/docs/api.txt of both modules, keeping their output_group lines. Returns the problems left."""
    problems = []
    for module in MODULES:
        path = os.path.join(root, API_TEXT % module)
        old = ""
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                old = f.read()
        parts = parse_api_text(old)
        if not old:
            # //docs:api_test reads the file, so Bazel needs it before the first run.
            with open(path, "w", encoding="utf-8") as f:
                f.write(render_api_text(module, [], [], []))
        try:
            extract = bazel_extract_lines(root, module)
        except (OSError, ValueError, __import__("subprocess").CalledProcessError) as e:
            problems.append("%s: `bazel run //docs:api_test -- --write=PATH` in %s failed: %s" % (API_TEXT % module, module, e))
            continue
        with open(path, "w", encoding="utf-8") as f:
            f.write(render_api_text(module, extract, flag_lines(tree, module), parts["output_group"], kwarg_lines(tree, module)))
        print("wrote " + API_TEXT % module)
        problems.extend(output_group_problems(tree, module, parse_api_text(render_api_text(module, extract, [], parts["output_group"]))))
    return problems


# ---------------------------------------------------------------------------
# Tests


class ParserTest(unittest.TestCase):
    """The parser on small trees, so a change to it shows what it reads."""

    FILES = {
        "rules_dart/BUILD.bazel": "",
        "rules_dart/dart/BUILD.bazel": (
            'bool_flag(name = "on", build_setting_default = False, visibility = ["//visibility:public"])\n'
            "# Experimental. Changes in any minor release.\n"
            'bool_flag(name = "exp", build_setting_default = False, visibility = ["//visibility:public"])\n'
            'bool_flag(name = "hidden", build_setting_default = False)\n'
            'exports_files(["defs.bzl"], visibility = ["//visibility:public"])\n'
        ),
        "rules_dart/dart/defs.bzl": (
            'load("//dart/private:impl.bzl", _lib = "lib_rule", _lib_m = "lib_macro", _Info = "Info")\n'
            'visibility("public")\n'
            "def lib(name, *, deps = [], _hidden = None, **kwargs):\n"
            '    """A library.\n\n    Args:\n      name: The name.\n      deps: Deprecated. Use `srcs`.\n      **kwargs: The rule.\n    """\n'
            "    _lib(name = name, deps = deps, **kwargs)\n"
            "def lib2(name, **kwargs):\n"
            "    _lib_m(name = name, **kwargs)\n"
            "Info = _Info\n"
            "_private = 1\n"
        ),
        "rules_dart/dart/private/BUILD.bazel": "",
        "rules_dart/dart/private/impl.bzl": (
            '_COMMON = {"srcs": attr.label_list(), "_tool": attr.label()}\n'
            "lib_rule = rule(implementation = None, attrs = _COMMON | {\n"
            '    "mode": attr.string(doc = "Experimental. " + "The mode."),\n'
            '    "hidden_attr": attr.string(),\n'
            "})\n"
            "lib_macro = macro(implementation = None, inherit_attrs = lib_rule, attrs = {\n"
            '    "hidden_attr": None,\n'
            '    "extra": attr.bool(),\n'
            "})\n"
            'Info = provider(doc = "Info.", fields = {"a": "Deprecated. Old.", "b": "New."})\n'
        ),
        "rules_dart/dart/private/hidden.bzl": 'visibility("public")\nx = 1\n',
        "rules_dart/dart/private/check.bzl": (
            'CHECK = "dart_check"\n'
            "def _impl(ctx):\n"
            "    if CHECK in ctx.disabled_features or \"dart_size\" in getattr(ctx, \"features\", []):\n"
            "        return []\n"
            '    return "unrelated" in ctx.attr.names\n'
        ),
        "rules_dart/dart/tests/fixture.bzl": 'def _impl(ctx):\n    return "test_only" in ctx.features\n',
        "rules_dart/dart/tests/BUILD.bazel": 'bool_flag(name = "t", visibility = ["//visibility:public"])\n',
        "rules_dart/gazelle/dart/language.go": (
            'const splitDirective = "dart_split"\n'
            'func (*dartLang) KnownDirectives() []string {\n\treturn []string{\n\t\t"dart_package_name",\n\t\tsplitDirective,\n\t}\n}\n'
        ),
        "rules_dart/dart/shim.bzl": '# public-api: shim\nvisibility("public")\nold_helper = 1\n',
        "rules_dart/dart/partial.bzl": (
            'visibility("public")\n'
            "public_val = 1\n"
            "# public-api: shim-exports-below\n"
            "compat_val = 2\n"
        ),
    }

    def api(self):
        return collect(Tree(dict(self.FILES)))

    def test_lists_public_files_symbols_and_members(self):
        text = render(self.api(), [])
        self.assertIn("### `@rules_dart//dart:defs.bzl`", text)
        self.assertNotIn("hidden.bzl", text)
        self.assertNotIn("_private", text)
        self.assertIn("- `lib` (macro or function)", text)
        self.assertIn("  - `deps` (parameter) **deprecated**", text)
        self.assertNotIn("_hidden", text)
        self.assertIn("  - `**kwargs`: the other attributes of rule `lib_rule`\n", text)
        self.assertIn("    - `mode` (attribute) **experimental**", text)
        self.assertIn("    - `srcs` (attribute)", text)
        self.assertNotIn("_tool", text)
        self.assertIn("- `lib2` (macro or function)", text)
        self.assertIn("    - `extra` (attribute)", text)
        self.assertNotIn("    - `hidden_attr` (attribute)\n  - `lib`", text)
        self.assertIn("### `@rules_dart//dart:defs.bzl`\n", text)
        lib2_section = text.split("- `lib2` (macro or function)")[1].split("- `Info`")[0]
        self.assertIn("    - `extra` (attribute)", lib2_section)
        self.assertIn("    - `mode` (attribute)", lib2_section)
        self.assertNotIn("hidden_attr", lib2_section)
        self.assertIn("- `Info` (provider)", text)
        self.assertIn("  - `a` (field) **deprecated**", text)
        self.assertNotIn("shim.bzl", text)
        self.assertNotIn("old_helper", text)
        self.assertIn("### `@rules_dart//dart:partial.bzl`", text)
        self.assertIn("- `public_val` (value)", text)
        self.assertNotIn("compat_val", text)

    def test_lists_public_targets_and_directives(self):
        text = render(self.api(), [])
        self.assertIn("- `@rules_dart//dart:on` (bool_flag)\n", text)
        self.assertIn("- `@rules_dart//dart:exp` (bool_flag) **experimental**", text)
        self.assertIn("- `@rules_dart//dart:defs.bzl` (file)", text)
        self.assertNotIn(":hidden", text)
        self.assertNotIn("dart/tests:t", text)
        self.assertIn("- `# gazelle:dart_package_name`", text)
        self.assertIn("- `# gazelle:dart_split`", text)
        self.assertIn("- `dart_check` (feature:", text)
        self.assertIn("- `dart_size` (feature:", text)
        self.assertNotIn("unrelated", text)
        self.assertNotIn("test_only", text)

    def test_notes_must_match_the_list(self):
        api = self.api()

        def note(ident, kind):
            return {"id": ident, "kind": kind, "by": "#1", "note": "a pull request"}

        good = [
            note("@rules_dart//dart:defs.bzl%lib", "remove"),
            note("@rules_dart//dart:on", "deprecate"),
            note("@rules_dart//dart:new_flag", "add"),
        ]
        self.assertEqual([], check_notes(api, good))
        text = render(api, good)
        self.assertIn("- `lib` (macro or function) (**pending removal**, #1: a pull request)", text)
        self.assertIn("- `@rules_dart//dart:new_flag` (#1: a pull request)", text)
        done = [
            note("@rules_dart//dart:defs.bzl%gone", "remove"),
            note("@rules_dart//dart:on", "add"),
            note("@rules_dart//dart:defs.bzl%lib.deps", "deprecate"),
        ]
        self.assertEqual(3, len(check_notes(api, done)))
        self.assertTrue(all(resolved(n, statuses(api)) for n in done))
        stale = [note("@rules_dart//dart:defs.bzl%gone", "change")]
        self.assertEqual(1, len(check_notes(api, stale)))
        self.assertFalse(resolved(stale[0], statuses(api)))

    def test_status_after_a_type(self):
        self.assertEqual("deprecated", status_of("depset[File]: Deprecated. Old files."))
        self.assertEqual("experimental", status_of("depset[(str, str)]: Experimental. A pair."))
        self.assertEqual("", status_of("File or None: the deprecated tool, until 2.0."))
        self.assertEqual("experimental", status_of("EXPERIMENTAL. Whether ..."))


def page_table(page):
    """{module: (set of .bzl labels, set of extension names)} of the files table of docs/API-STABILITY.md."""
    rows = {}
    for line in page.splitlines():
        m = re.match(r"^\| `(rules_dart|rules_flutter)` \| (`@.*\.bzl`) \| (.*) \|$", line)
        if m:
            files = set(re.findall(r"`(@[^`]+\.bzl)`", m.group(2)))
            extensions = set(re.findall(r"`([^`]+)`", m.group(3)))
            rows[m.group(1)] = (files, extensions)
    return rows


def public_files(api):
    """{module: (set of .bzl labels, set of module extension names)} of the list."""
    found = {}
    for module, sections in api.items():
        files = {heading.strip("`") for heading, _ in sections if heading.endswith(".bzl`")}
        extensions = {
            e.text.split("`")[1] for heading, entries in sections for e in entries if e.text.endswith("(module extension)")
        }
        found[module] = (files, extensions)
    return found


class PublicApiListTest(unittest.TestCase):
    """docs/public-api.md is what the code says, and API-STABILITY.md names its files."""

    def test_page_names_the_public_files(self):
        api, _, _ = generate()
        with open(os.path.join(ROOT, PAGE), encoding="utf-8") as f:
            table = page_table(f.read())
        for module, (files, extensions) in public_files(api).items():
            self.assertIn(module, table, "%s has no row for %s in its table of files" % (PAGE, module))
            self.assertEqual(sorted(files), sorted(table[module][0]), "public files of %s in %s" % (module, PAGE))
            self.assertEqual(sorted(extensions), sorted(table[module][1]), "module extensions of %s in %s" % (module, PAGE))

    def test_flutter_settings_only_apple_backend(self):
        api, _, _ = generate()
        settings = []
        for heading, entries in api["rules_flutter"]:
            if heading.startswith("Public targets"):
                settings = [
                    e.ident
                    for e in entries
                    if e.ident.startswith("@rules_flutter//flutter/settings:")
                ]
        self.assertEqual(
            [
                "@rules_flutter//flutter/settings:apple_backend",
            ],
            sorted(settings),
        )

    def test_analysis_api_classification(self):
        api, _, _ = generate()
        found = statuses(api)
        self.assertNotIn("@rules_dart//dart/lints:rules_dart_project_lints", found)
        for flag in (
            "@rules_dart//dart:analyzer_summaries",
            "@rules_dart//dart:analyzer_split_summaries",
            "@rules_dart//dart:analyzer_summary_tool",
        ):
            self.assertEqual("experimental", found.get(flag), flag)
        for stable in (
            "@rules_dart//dart:analysis_config",
            "@rules_dart//dart:analyze.bzl%dart_analyze",
            "@rules_dart//dart:providers.bzl%DartAnalysisOptionsInfo",
            "@rules_dart//dart:defs.bzl%dart_analysis_options",
            "@rules_dart//dart:defs.bzl%dart_analysis_config",
            "@rules_dart//dart:defs.bzl%dart_analysis_test",
            "@rules_dart//dart:defs.bzl%dart_fix",
            "@rules_dart//dart:defs.bzl%dart_format",
        ):
            self.assertEqual("", found.get(stable), stable)

    def test_no_internal_public_rule_attributes(self):
        api, notes, _ = generate()
        removed = {n["id"] for n in notes if n["kind"] == "remove"}
        allowed_rule_attrs = {
            "@rules_dart//dart:defs.bzl%dart_binary.modular_kernel",
            "@rules_dart//dart:defs.bzl%dart_package_member.hook_error",
            "@rules_dart//dart:defs.bzl%dart_test.modular_kernel",
            "@rules_dart//dart/pub:pub_lock_package.bzl%dart_package_member.hook_error",
        }
        offenders = []

        def visit(entry, parent_removed):
            is_removed = parent_removed or (entry.ident in removed)
            if "(attribute)" in entry.text and not is_removed and entry.ident not in allowed_rule_attrs:
                low = entry.doc.lower()
                if "internal" in low or "leave it unset" in low:
                    offenders.append((entry.ident, entry.doc))
            for child in entry.children:
                visit(child, is_removed)

        for sections in api.values():
            for _, entries in sections:
                for entry in entries:
                    visit(entry, False)
        self.assertEqual([], offenders)

    def test_list_is_current(self):
        api, notes, text = generate()
        problems = check_notes(api, notes)
        self.assertEqual([], problems, "\n".join(problems))
        with open(os.path.join(ROOT, LIST), encoding="utf-8") as f:
            checked_in = f.read()
        if checked_in != text:
            import difflib

            diff = "".join(
                difflib.unified_diff(
                    checked_in.splitlines(True), text.splitlines(True), LIST + " (checked in)", LIST + " (from the code)"
                )
            )
            self.fail(
                "The public API changed, and %s does not say so yet. If the change is meant, run\n"
                "  python3 -I docs/public_api_test.py --update\n"
                "and commit %s (see docs/API-STABILITY.md for what a change needs).\n%s" % (LIST, LIST, diff)
            )


class ApiTextTest(unittest.TestCase):
    """<module>/docs/api.txt has the flags of the code and output groups the code returns.

    Its `@` lines are checked by //docs:api_test of the module, which reads the doc extracts.
    """

    def test_flags_and_layout_are_current(self):
        tree = Tree.on_disk()
        for module in MODULES:
            path = os.path.join(ROOT, API_TEXT % module)
            self.assertTrue(os.path.exists(path), "%s is missing; run python3 -I docs/public_api_test.py --update" % (API_TEXT % module))
            with open(path, encoding="utf-8") as f:
                checked_in = f.read()
            parts = parse_api_text(checked_in)
            want = render_api_text(module, parts["@"], flag_lines(tree, module), parts["output_group"], kwarg_lines(tree, module))
            if checked_in != want:
                import difflib

                diff = "".join(difflib.unified_diff(checked_in.splitlines(True), want.splitlines(True), "checked in", "from the code"))
                self.fail(
                    "%s is not current (its flags, the attributes macros take through **kwargs, order or header). Run\n"
                    "  python3 -I docs/public_api_test.py --update\n"
                    "and commit it.\n%s" % (API_TEXT % module, diff)
                )

    def test_output_groups_are_returned(self):
        tree = Tree.on_disk()
        for module in MODULES:
            with open(os.path.join(ROOT, API_TEXT % module), encoding="utf-8") as f:
                problems = output_group_problems(tree, module, parse_api_text(f.read()))
            self.assertEqual([], problems, "\n".join(problems))


class ApiTextParserTest(unittest.TestCase):
    def test_flag_lines(self):
        tree = Tree(ParserTest.FILES)
        self.assertEqual(
            [
                "flag @rules_dart//dart:exp bool_flag default=False [experimental]",
                "flag @rules_dart//dart:on bool_flag default=False",
            ],
            flag_lines(tree, "rules_dart"),
        )

    def test_kwarg_lines(self):
        lines = kwarg_lines(Tree(ParserTest.FILES), "rules_dart")
        self.assertTrue(lines, "lib passes **kwargs to a rule")
        self.assertTrue(
            all(
                l.startswith("@rules_dart//dart:defs.bzl lib kwarg ")
                or l.startswith("@rules_dart//dart:defs.bzl lib2 kwarg ")
                for l in lines
            ),
            lines,
        )
        self.assertIn("@rules_dart//dart:defs.bzl lib kwarg srcs LABEL_LIST default=(none)", lines)
        self.assertIn("@rules_dart//dart:defs.bzl lib2 kwarg extra BOOLEAN default=(none)", lines)
        self.assertIn("@rules_dart//dart:defs.bzl lib2 kwarg mode STRING default=(none) [experimental]", lines)
        self.assertFalse([l for l in lines if " kwarg _" in l or " kwarg deps " in l], "no private attribute, no named parameter")
        self.assertFalse([l for l in lines if " lib2 kwarg hidden_attr " in l], "attrs=None hides inherited attribute")

    def test_render_parses_back(self):
        text = render_api_text("rules_dart", ["@b x function", "@a y rule"], ["flag @x//:f bool_flag default=True"], ["output_group y g"])
        parts = parse_api_text(text)
        self.assertEqual(["@a y rule", "@b x function"], parts["@"])
        self.assertEqual(["flag @x//:f bool_flag default=True"], parts["flag"])
        self.assertEqual(["output_group y g"], parts["output_group"])
        self.assertEqual(text, render_api_text("rules_dart", parts["@"], parts["flag"], parts["output_group"]))

    def test_output_group_problems(self):
        files = dict(ParserTest.FILES)
        files["rules_dart/dart/private/groups.bzl"] = "def _impl(ctx):\n    return [OutputGroupInfo(snapshot = depset())]\n"
        tree = Tree(files)
        parts = parse_api_text("@rules_dart//dart:defs.bzl lib function\noutput_group lib snapshot\noutput_group lib nope\noutput_group gone snapshot\n")
        problems = output_group_problems(tree, "rules_dart", parts)
        self.assertEqual(2, len(problems), problems)
        self.assertIn("group nope", problems[0])
        self.assertIn("names gone", problems[1])


def main(argv):
    if argv[1:] == ["--update"]:
        problems = update()
        for p in problems:
            print("public_api_test: " + p, file=sys.stderr)
        return 1 if problems else 0
    if argv[1:]:
        print("usage: python3 -I docs/public_api_test.py [--update]", file=sys.stderr)
        return 2
    result = unittest.main(argv=argv[:1], exit=False, verbosity=1).result
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
