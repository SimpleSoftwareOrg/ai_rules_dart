"""The files that each part of Dart CI and Flutter CI reads through Bazel, worked out from the repository's own text.

ci-inputs.json declares by hand which areas a part reads; the selection leaves a part out when none of them changed. This
module finds what a part really reads, so that ci_select_test.py can fail when a declaration falls behind:

- where a part runs: the steps its matrix row runs (a step whose `if` compares a matrix value that the row does not have is
  not its step), each in its working-directory, the folders its row names, and the folders its scripts `cd` to;
- what it starts from: every package of each e2e workspace it names or runs in, the labels its steps name (`//pkg:t`,
  `//pkg/...`, `@rules_dart//pkg`, a `-//pkg/...` taken away), and the labels of the MODULE.bazel of each workspace;
- what that reaches, as `bazel query 'buildfiles(deps(...)) + deps(...)'` would: a target reads the files and the targets
  that the strings of its call name and its globs match, the .bzl files that define what it calls with every label they
  name (attribute defaults, toolchains), and every .bzl file its package loads.

It reads text only, so it runs in a second where a query would fetch the SDKs of every workspace. It errs on the side of
reading more: a name that a loop makes or code finishes (`"//pkg:" + name`) reads the targets whose names the code spells
out, or the whole package. What it cannot see: a file that a test opens by a path it computes at run time, which a query
does not see either.
"""

import ast
import functools
import os
import posixpath
import re

PLACEHELD = re.compile(r"(@@?[\w.+~{}%-]*)?//([\w./+{}%-]*)(:[\w./+@={}%-]*)?")
HOLE = re.compile(r"%[sr]|\{[^}]*\}")
LABEL = re.compile(r"(?<![\w:/@])(@@?[\w.+~-]*)?//([\w./+-]*)(?::([^\s\"',)]*))?")
WHOLE_LABEL = re.compile(r"(@@?[\w.+~-]*)?//[\w./+-]*(:[\w./+@=-]*)?")
STEP_LABEL = re.compile(r"(?<![\w:/@\\-])(-?)((?:@@?[\w.+~-]*)?//[\w./+-]*(?::[^\s\"',)]*)?)")
SCRIPT = re.compile(r"(?<![\w-])((?:\.{1,2}/|[\w.-]+/)*[\w.-]+\.(?:sh|bash|py|ps1))\b")
CD = re.compile(r"\bcd +(\"[^\"]*\"|'[^']*'|[^\s;&|)]+)")
BUILD = ("BUILD.bazel", "BUILD")
# Calls and arguments that name no input: who may see a target, its tags, the platforms it is for.
SKIP_CALLS = ("visibility", "package_group", "package", "licenses")
SKIP_ARGS = ("visibility", "default_visibility", "packages", "doc", "tags", "target_compatible_with", "exec_compatible_with")


def walk(node):
    """ast.walk, without the calls and arguments that name no input."""
    todo = [node]
    while todo:
        n = todo.pop()
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in SKIP_CALLS:
            continue
        if isinstance(n, ast.keyword) and n.arg in SKIP_ARGS:
            continue
        yield n
        todo.extend(ast.iter_child_nodes(n))


def literal(node, env):
    """The value of a Starlark expression made of literals, names of `env` and the few operations that name targets: `+`,
    `%`, comparisons, `not`/`and`/`or`, subscripts and slices, len(), and the str methods format, replace and the like. It
    runs no code: anything else raises ValueError."""
    if isinstance(node, ast.Constant):
        return node.value
    if isinstance(node, ast.Name):
        if node.id in env:
            return env[node.id]
        if node.id in ("True", "False", "None"):
            return {"True": True, "False": False, "None": None}[node.id]
        raise ValueError(node.id)
    if isinstance(node, (ast.List, ast.Tuple, ast.Set)):
        items = [literal(e, env) for e in node.elts]
        return tuple(items) if isinstance(node, ast.Tuple) else items
    if isinstance(node, ast.Dict):
        return {literal(k, env): literal(v, env) for k, v in zip(node.keys, node.values)}
    if isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Mod)):
        left, right = literal(node.left, env), literal(node.right, env)
        if isinstance(node.op, ast.Add) and type(left) is type(right) and isinstance(left, (str, list, tuple, int)):
            return left + right
        if isinstance(node.op, ast.Mod) and isinstance(left, str):
            return left % (right if isinstance(right, tuple) else (right,))
        raise ValueError("operands")
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.Not, ast.USub)):
        value = literal(node.operand, env)
        return (not value) if isinstance(node.op, ast.Not) else -value
    if isinstance(node, ast.BoolOp):
        values = [literal(v, env) for v in node.values]
        return all(values) if isinstance(node.op, ast.And) else any(values)
    if isinstance(node, ast.Compare) and len(node.ops) == 1:
        a, b = literal(node.left, env), literal(node.comparators[0], env)
        ops = {ast.Eq: a == b, ast.NotEq: a != b} if not isinstance(node.ops[0], (ast.In, ast.NotIn)) else {ast.In: a in b, ast.NotIn: a not in b}
        if type(node.ops[0]) in ops:
            return ops[type(node.ops[0])]
        raise ValueError("comparison")
    if isinstance(node, ast.IfExp):
        return literal(node.body if literal(node.test, env) else node.orelse, env)
    if isinstance(node, ast.Subscript):
        value = literal(node.value, env)
        if isinstance(node.slice, ast.Slice):
            parts = [literal(x, env) if x is not None else None for x in (node.slice.lower, node.slice.upper, node.slice.step)]
            return value[slice(*parts)]
        return value[literal(node.slice, env)]
    if isinstance(node, ast.Call) and not node.keywords and isinstance(node.func, ast.Name) and node.func.id in ("len", "str"):
        (arg,) = [literal(a, env) for a in node.args]
        return len(arg) if node.func.id == "len" else str(arg)
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
        target = literal(node.func.value, env)
        method = node.func.attr
        allowed = {str: ("format", "replace", "lower", "upper", "strip", "lstrip", "rstrip", "removeprefix", "removesuffix", "split"), dict: ("items", "keys", "values")}
        if method in allowed.get(type(target), ()):
            args = [literal(a, env) for a in node.args]
            kwargs = {k.arg: literal(k.value, env) for k in node.keywords if k.arg}
            out = getattr(target, method)(*args, **kwargs)
            return list(out) if isinstance(target, dict) else out
    raise ValueError(type(node).__name__)


def comprehend(generators, env):
    """The scopes that the `for` and `if` clauses of a comprehension make, each a copy of env with the loop's names."""
    scopes = [dict(env)]
    for gen in generators:
        following = []
        for scope in scopes:
            for item in literal(gen.iter, scope):
                inner = dict(scope)
                bind(gen.target, item, inner)
                if all(literal(cond, inner) for cond in gen.ifs):
                    following.append(inner)
        scopes = following
    return scopes


def bind(target, value, scope):
    if isinstance(target, ast.Name):
        scope[target.id] = value
    elif isinstance(target, (ast.Tuple, ast.List)) and len(target.elts) == len(value):
        for t, v in zip(target.elts, value):
            bind(t, v, scope)
    else:
        raise ValueError("target")


def is_load(stmt):
    return isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Call) and isinstance(stmt.value.func, ast.Name) and stmt.value.func.id == "load" and bool(stmt.value.args) and isinstance(stmt.value.args[0], ast.Constant)


class Graph:
    """The packages, targets and .bzl files of the repository, and what they reach. Nodes: ("file", path), ("loaded",
    path) (a .bzl file that a package loads: it and the files it loads), ("target", package, name), ("pkg", package) (every
    target of a package) and ("some", package, file) (the targets of a package whose names the file spells out)."""

    def __init__(self, paths, text):
        """paths: every file of the repository; text(path): its text."""
        self.paths = set(paths)
        self.text = functools.lru_cache(None)(text)
        self.packages = {posixpath.dirname(p) for p in self.paths if posixpath.basename(p) in BUILD}
        self.workspaces = {posixpath.dirname(p) for p in self.paths if posixpath.basename(p) == "MODULE.bazel"}
        self.files_of = {}
        for p in self.paths:
            self.files_of.setdefault(self.package(p), []).append(p)
        for name in ("targets", "bzl", "repos", "parsed", "own_spelling", "spelled", "ignores"):
            setattr(self, name, functools.lru_cache(None)(getattr(self, name)))
        self.parent = {}

    def package(self, path):
        d = posixpath.dirname(path)
        while d and d not in self.packages and d not in self.workspaces:
            d = posixpath.dirname(d)
        return d

    def workspace(self, path):
        """The folder of the nearest MODULE.bazel above a path; "" when there is none."""
        d = path if path in self.workspaces else posixpath.dirname(path)
        while d not in self.workspaces:
            if not d or d.startswith(("/", "..")):
                return ""
            d = posixpath.dirname(d)
        return d

    def workspace_of(self, package):
        return self.workspace(package + "/BUILD.bazel") if package else ""

    def repos(self, workspace):
        """{apparent name: folder} of the modules of this repository that a workspace depends on, and of itself."""
        text = self.text(posixpath.join(workspace, "MODULE.bazel")) if workspace in self.workspaces else ""
        names = {}
        for m in re.finditer(r"bazel_dep\(([^)]*)\)", text, re.S):
            n = re.search(r"\bname\s*=\s*\"([^\"]+)\"", m[1])
            r = re.search(r"repo_name\s*=\s*\"([^\"]+)\"", m[1])
            if n:
                names[n[1]] = r[1] if r else n[1]
        out = {}
        for m in re.finditer(r"local_path_override\(([^)]*)\)", text, re.S):
            n = re.search(r"module_name\s*=\s*\"([^\"]+)\"", m[1])
            p = re.search(r"\bpath\s*=\s*\"([^\"]+)\"", m[1])
            if n and p:
                out[names.get(n[1], n[1])] = posixpath.normpath(posixpath.join(workspace, p[1]))
        # --override_module in a .bazelrc of the workspace (.bazelrc.checkout takes the sibling rules_dart/ for a module
        # whose MODULE.bazel names the registry's); a relative path is from the workspace, where Bazel runs
        for rc in sorted(p for p in self.paths if posixpath.dirname(p) == workspace and posixpath.basename(p).startswith(".bazelrc")):
            for m in re.finditer(r"^[^#\n]*--override_module[= ]([\w.+-]+)=(\S+)", self.text(rc), re.M):
                if not m[2].startswith(("/", "%", "~")):
                    out[names.get(m[1], m[1])] = posixpath.normpath(posixpath.join(workspace, m[2]))
        own = re.search(r"\bmodule\(\s*name\s*=\s*\"([^\"]+)\"", text)
        if own:
            out[own[1]] = workspace
        return out

    def ignores(self, base):
        path = posixpath.join(base, ".bazelignore")
        if path not in self.paths:
            return ()
        return tuple(l.strip().strip("/") for l in self.text(path).splitlines() if l.strip() and not l.lstrip().startswith("#"))

    def ignored(self, base, pkg):
        """.bazelignore takes the folder out of that repository."""
        return any(pkg == l or pkg.startswith(l + "/") for l in self.ignores(base))

    def resolve(self, string, workspace, package, origin=None):
        """The nodes that a string of a file in this workspace (and package, for a BUILD file) names."""
        out = []
        shaped = PLACEHELD.fullmatch(string)
        if shaped and HOLE.search(string):
            # A label that `%` or `.format()` fills in: by its package when the code fills in only the name, by every
            # package below the literal start of the package otherwise (unresolved() fails on that one unless declared).
            repo, pkg, name = shaped[1], shaped[2], (shaped[3] or ":")[1:]
            if repo and HOLE.search(repo):
                return []  # a repository that code names is one a repository rule writes, never a module of this one
            base = self.repos(workspace).get(repo.lstrip("@")) if repo else workspace
            if base is None:
                return []
            if HOLE.search(pkg):
                return self.resolve("//" + HOLE.split(pkg)[0].rpartition("/")[0] + "/...", base, None) if HOLE.split(pkg)[0].rpartition("/")[0] else self.resolve("//...", base, None)
            folder = posixpath.normpath(posixpath.join(base, pkg)) if pkg else base
            return [("some", folder, origin)] if folder in self.packages else []
        for m in LABEL.finditer(string):
            repo, pkg, name = m[1], m[2], m[3]
            if repo:
                base = self.repos(workspace).get(repo.lstrip("@"))
                if base is None:
                    continue  # another module: its files are not in this repository
            else:
                base = workspace
            if pkg.endswith("/") and name is None:
                pkg += "..."  # a package that code finishes: every package below what is written
            if pkg == "..." or pkg.endswith("/..."):
                top = posixpath.normpath(posixpath.join(base, pkg[:-3])) if pkg[:-3].strip("/") else base
                out += [("pkg", p) for p in self.packages if (p == top or p.startswith(top + "/")) and self.workspace_of(p) == base and not self.ignored(base, p[len(base) + 1:])]
                continue
            if not pkg and not name or self.ignored(base, pkg):
                continue
            folder = posixpath.normpath(posixpath.join(base, pkg)) if pkg else base
            if name == "":
                out += [("some", folder, origin)] if folder in self.packages else []  # `"//pkg:" + name`
            else:
                out += self.node(folder, name or posixpath.basename(pkg))
        if string == ":" and package is not None:
            out.append(("some", package, origin))
        elif string.startswith(":") and package is not None:
            out += self.node(package, string[1:])
        elif package is not None and not string.startswith(("//", "@")) and re.fullmatch(r"[\w./+-]+", string):
            path = posixpath.join(package, string)
            if path in self.paths:
                out.append(("file", path))
        return out

    def node(self, folder, name):
        path = posixpath.join(folder, name)
        if path in self.paths:
            return [("file", path)]
        if folder not in self.packages:
            return []  # no package: not a label of this repository
        return [("target", folder, name)]

    def build_file(self, package):
        return next((posixpath.join(package, b) for b in BUILD if posixpath.join(package, b) in self.paths), None)

    def parsed(self, path):
        try:
            return ast.parse(self.text(path))
        except (SyntaxError, ValueError):
            return None

    def targets(self, package):
        """{name: (strings, globs)} of the targets of a package. " other" holds those of calls without a name, " loads" the
        files the package loads, "*" those of loops whose names this parse cannot work out. A string " load X" stands for the
        .bzl file X that defines a name the target uses. None when the BUILD file does not parse."""
        tree = self.parsed(self.build_file(package))
        if tree is None:
            return None
        assigned, symbols = {}, {}
        for stmt in tree.body:
            if is_load(stmt):
                call = stmt.value
                for a in call.args[1:]:
                    if isinstance(a, ast.Constant):
                        symbols.setdefault(a.value, []).append(call.args[0].value)
                for k in call.keywords:
                    symbols.setdefault(k.arg, []).append(call.args[0].value)
            elif isinstance(stmt, ast.Assign):
                for t in stmt.targets:
                    if isinstance(t, ast.Name):
                        assigned[t.id] = stmt.value

        def strings(node, seen=()):
            got, globs = [], []
            for name in {n.id for n in ast.walk(node) if isinstance(n, ast.Name)}:
                got += [" load " + f for f in symbols.get(name, ())]
            for n in walk(node):
                if isinstance(n, ast.Constant) and isinstance(n.value, str):
                    got.append(n.value)
                elif isinstance(n, ast.Name) and n.id in assigned and n.id not in seen:
                    more = strings(assigned[n.id], (*seen, n.id))
                    got += more[0]
                    globs += more[1]
                elif isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == "glob":
                    include = n.args[0] if n.args else next((k.value for k in n.keywords if k.arg == "include"), None)
                    exclude = n.args[1] if len(n.args) > 1 else next((k.value for k in n.keywords if k.arg == "exclude"), None)
                    globs.append(tuple(tuple(c.value for c in walk(x) if isinstance(c, ast.Constant) and isinstance(c.value, str)) if x is not None else () for x in (include, exclude)))
            return got, globs

        out = {" other": ([], []), " loads": []}
        for stmt in tree.body:
            if is_load(stmt):
                out[" loads"].append(stmt.value.args[0].value)
            elif isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Call):
                name = next((k.value.value for k in stmt.value.keywords if k.arg == "name" and isinstance(k.value, ast.Constant)), None)
                got, globs = strings(stmt.value)
                if name:
                    out[name] = (got, globs)
                else:
                    out[" other"][0].extend(got)
                    out[" other"][1].extend(globs)
            elif isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Constant) or isinstance(stmt, ast.Assign):
                continue  # a docstring; an assignment counts where a target uses it
            else:
                got, globs = strings(stmt)
                made = self.made(stmt, tree, package)
                for name in made if made is not None else ["*"]:
                    old = out.setdefault(name, ([], []))
                    old[0].extend(got)
                    old[1].extend(globs)
        return out

    def constants(self, tree, package):
        """The names of a BUILD file whose values are literals, its own and those it loads."""
        env = {}
        workspace = self.workspace_of(package)
        for stmt in tree.body:
            if is_load(stmt):
                call = stmt.value
                wanted = {a.value: a.value for a in call.args[1:] if isinstance(a, ast.Constant)}
                wanted.update({k.arg: k.value.value for k in call.keywords if isinstance(k.value, ast.Constant)})
                for kind, *rest in self.resolve(call.args[0].value, workspace, package):
                    loaded = self.parsed(rest[0]) if kind == "file" else None
                    for s in loaded.body if loaded else []:
                        if isinstance(s, ast.Assign) and len(s.targets) == 1 and isinstance(s.targets[0], ast.Name):
                            for local, remote in wanted.items():
                                if s.targets[0].id == remote:
                                    try:
                                        env[local] = ast.literal_eval(s.value)
                                    except ValueError:
                                        pass
            elif isinstance(stmt, ast.Assign) and len(stmt.targets) == 1 and isinstance(stmt.targets[0], ast.Name):
                try:
                    env[stmt.targets[0].id] = ast.literal_eval(stmt.value)
                except ValueError:
                    pass
        return env

    def made(self, stmt, tree, package):
        """The names of the targets that a list comprehension of literals makes; None when this cannot work them out."""
        comps = [n for n in ast.walk(stmt) if isinstance(n, (ast.ListComp, ast.GeneratorExp, ast.SetComp))]
        if len(comps) != 1:
            return None
        comp = comps[0]
        calls = [comp.elt] if isinstance(comp.elt, ast.Call) else list(comp.elt.elts) if isinstance(comp.elt, ast.Tuple) else []
        exprs = [k.value for c in calls if isinstance(c, ast.Call) for k in c.keywords if k.arg == "name"]
        if not calls or len(exprs) != len(calls):
            return None
        env, names = self.constants(tree, package), []
        try:
            for scope in comprehend(comp.generators, env):
                for expr in exprs:
                    names.append(literal(expr, scope))
        except (ValueError, TypeError, KeyError, IndexError):  # glob(), a name this parse does not know: every target
            return None
        return names if all(isinstance(n, str) for n in names) else None

    @staticmethod
    def glob_pattern(pattern):
        out = ""
        for piece in re.split(r"(\*\*/|\*\*|\*)", pattern):
            out += {"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*"}.get(piece, re.escape(piece))
        return re.compile(out)

    def globbed(self, package, globs):
        out = []
        for include, exclude in globs:
            inc, exc = [self.glob_pattern(p) for p in include], [self.glob_pattern(p) for p in exclude]
            for path in self.files_of.get(package, []):
                rel = path[len(package) + 1:] if package else path
                if any(p.fullmatch(rel) for p in inc) and not any(p.fullmatch(rel) for p in exc):
                    out.append(("file", path))
        return out

    def bzl(self, path):
        """The nodes a .bzl file names: its whole labels (not those in the text of a docstring) and the files it loads."""
        if path not in self.paths:
            return []
        workspace, tree, nodes = self.workspace(path), self.parsed(path), []
        strings = [n.value for n in walk(tree) if isinstance(n, ast.Constant) and isinstance(n.value, str)] if tree else re.findall(r"\"([^\"\n]*)\"", self.text(path))
        for s in strings:
            if WHOLE_LABEL.fullmatch(s) or self.started(s):
                nodes += self.resolve(s, workspace, None, path)
        for s in re.findall(r"load\(\s*\"([^\"]+)\"", self.text(path)):
            nodes += [n for n in self.resolve(s, workspace, posixpath.dirname(path)) if n[0] == "file"]
        return nodes

    @staticmethod
    def started(text):
        """A label that code fills in and whose package code does not write all of: "//pkg:%s", "//pkg/x_{}:y". One with a
        package of holes alone is a label of data ("//%s:%s" % (ctx.label.package, ...)) or one that unresolved() fails on."""
        m = PLACEHELD.fullmatch(text)
        return bool(m and HOLE.search(text) and (not HOLE.search(m[2]) or HOLE.split(m[2])[0].rpartition("/")[0]))

    def own_spelling(self, path):
        """(strings, files it loads) of one file; a BUILD file spells the names of all its targets, so its own do not count."""
        tree = self.parsed(path)
        if tree is None:
            return set(re.findall(r"\"([^\"\n]*)\"", self.text(path))), []
        own = {n.value for n in ast.walk(tree) if isinstance(n, ast.Constant) and isinstance(n.value, str)} if posixpath.basename(path) not in BUILD else set()
        loads = [rest[0] for stmt in tree.body if is_load(stmt) for kind, *rest in self.resolve(stmt.value.args[0].value, self.workspace(path), posixpath.dirname(path)) if kind == "file"]
        return own, loads

    def spelled(self, path):
        """The strings of a file and of the files it loads."""
        out, seen, todo = set(), set(), [path]
        while todo:
            p = todo.pop()
            if p in seen or p not in self.paths:
                continue
            seen.add(p)
            strings, loads = self.own_spelling(p)
            out |= strings
            todo += loads
        return out

    def closure(self, starts):
        """Every file that the nodes reach; `parent` says through what."""
        parent, files, seen, todo = {}, set(), set(), []

        def add(nodes, cur):
            for n in nodes:
                parent.setdefault(n, cur)
                todo.append(n)

        add(starts, None)
        while todo:
            node = todo.pop()
            if node in seen:
                continue
            seen.add(node)
            if node[0] == "loaded":
                files.add(node[1])
                if node[1].endswith(".bzl"):
                    add([("loaded", n[1]) for n in self.bzl(node[1]) if n[0] == "file" and n[1] != node[1] and n[1].endswith(".bzl")], node)
                continue
            if node[0] == "file":
                files.add(node[1])
                if node[1].endswith(".bzl"):
                    add([n for n in self.bzl(node[1]) if n != node], node)
                continue
            package = node[1]
            build = self.build_file(package)
            targets = self.targets(package) if build else None
            if targets is None:  # no BUILD file to read, or one this parse cannot: every file of the folder
                add([("file", p) for p in self.files_of.get(package, [])], node)
                continue
            workspace = self.workspace_of(package)
            names = [k for k in targets if not k.startswith(" ") and k != "*"]
            star = ["*"] if "*" in targets else []
            if node[0] == "target" and node[2] in names:
                chosen = [node[2]]
            elif node[0] == "target":
                # made by a macro (whose targets start with its name), by a loop, or an output that a call lists; Bazel has
                # no other targets, so a name that none of them makes belongs to a repository that a repository rule writes
                chosen = [k for k in names if node[2].startswith(k) or k.startswith(node[2]) or node[2] in targets[k][0]] + star
            elif node[0] == "some":
                spelled = (self.spelled(node[2]) if node[2] else set()) | set(targets.get("*", ([], []))[0])
                chosen = [k for k in names if k in spelled]
                chosen = chosen + star + [" other"] if chosen else names + star + [" other"]
            else:
                chosen = names + star + [" other"]
            files.add(build)
            # Loading the package reads every file it loads; the labels in a .bzl file count for the targets that use it.
            for load in targets[" loads"]:
                add([("loaded", n[1]) for n in self.resolve(load, workspace, package) if n[0] == "file"], node)
            for key in chosen:
                got, globs = targets[key]
                add(self.globbed(package, globs), node)
                for s in got:
                    add(self.resolve(s[6:], workspace, package) if s.startswith(" load ") else self.resolve(s, workspace, package, build), node)
        self.parent = parent
        return files

    def unresolved(self):
        """[(path, line, text)] of the labels in BUILD, .bzl and MODULE.bazel files whose package code puts together: a
        string like "//pkg/" or "@rules_x//pkg/" that `+` extends, or one whose package `%`, `.format()` or an f-string
        fills in; any string of a label of this repository whose package ends in "/" or, without a ":name", is no package
        (a prefix kept in a name, `_P = "//pkg/"`); and a join() of pieces one of which holds "//". The check cannot tell
        which packages those name, so it fails on them. Not counted: a string that starts no package (a label of test
        data, "//base"); a join of lines of text ("// a comment"); a name that code finishes ("//pkg:" + name,
        "//pkg:%s"; every target of the package counts), a label written out from its parts alone ("//%s:%s"), and a
        repository that code names or that is not a module of this repository."""
        local = {name for w in self.workspaces for name in self.repos(w)}

        def package_built(text, extended):
            m = PLACEHELD.fullmatch(text)
            if not m or "//" not in text or "://" in text:
                return False
            repo, pkg, name = m[1] or "", m[2], m[3]
            if repo and (HOLE.search(repo) or repo.lstrip("@").rstrip("+") not in local):
                return False
            if not HOLE.sub("", repo.lstrip("@") + pkg + (name or "")).strip("/:"):
                return False  # written out from parts alone
            return bool(HOLE.search(pkg)) or (extended and name is None)

        def prefix(text, path):
            m = None if "..." in text else LABEL.fullmatch(text)
            if not m or not m[2]:
                return False
            workspace = self.workspace(path)
            base = self.repos(workspace).get(m[1].lstrip("@")) if m[1] else workspace
            if base is None or m[3] is not None:
                return False
            folder = posixpath.join(base, m[2])
            if not m[2].endswith("/") and posixpath.normpath(folder) in self.packages or self.ignored(base, m[2].rstrip("/")):
                return False
            return any(p.startswith(folder) for p in self.packages)  # a prefix of packages; "//x" that is no start of any names none

        found = set()
        for path in sorted(self.paths):
            if not (posixpath.basename(path) in (*BUILD, "MODULE.bazel") or path.endswith(".bzl")):
                continue
            tree = self.parsed(path)
            pieces = {id(v) for n in ast.walk(tree) if isinstance(n, ast.JoinedStr) for v in n.values} if tree else set()
            for n in ast.walk(tree) if tree else []:
                if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in pieces and prefix(n.value, path):
                    found.add((path, n.lineno, n.value))
                if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "join" and n.args and isinstance(n.args[0], (ast.List, ast.Tuple)):
                    if any(isinstance(e, ast.Constant) and isinstance(e.value, str) and re.fullmatch(r"\S*//\S*", e.value) and "://" not in e.value for e in n.args[0].elts):
                        found.add((path, n.lineno, ast.unparse(n)))
                texts = []
                if isinstance(n, ast.BinOp) and isinstance(n.op, ast.Add):
                    texts = [(side.value, True) for side in (n.left, n.right) if isinstance(side, ast.Constant) and isinstance(side.value, str)]
                elif isinstance(n, ast.BinOp) and isinstance(n.op, ast.Mod) and isinstance(n.left, ast.Constant) and isinstance(n.left.value, str):
                    texts = [(n.left.value, False)]
                elif isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "format" and isinstance(n.func.value, ast.Constant) and isinstance(n.func.value.value, str):
                    texts = [(n.func.value.value, False)]
                elif isinstance(n, ast.JoinedStr):
                    texts = [("".join(v.value if isinstance(v, ast.Constant) else "{}" for v in n.values), False)]
                for text, extended in texts:
                    if package_built(text, extended):
                        found.add((path, n.lineno, text))
        return sorted(found)

    def why(self, path):
        """The chain of nodes through which the last closure reached a file."""
        node = next((n for n in (("file", path), ("loaded", path)) if n in self.parent), None)
        node = node or next((n for n in self.parent if n[0] in ("pkg", "target", "some") and n[1] == posixpath.dirname(path)), None)
        chain = []
        while node is not None and len(chain) < 12:
            chain.append(node)
            node = self.parent.get(node)
        return chain


def runs_for(condition, row):
    """False only when a conjunct of a step's `if` compares a matrix value that this row does not have."""
    c = re.sub(r"^\$\{\{(.*)\}\}$", r"\1", str(condition or "").strip(), flags=re.S).strip()
    if not c or "||" in c:
        return True
    for part in (p.strip() for p in c.split("&&")):
        m = re.fullmatch(r"matrix\.(\w+)\s*(==|!=)\s*'?([^']*?)'?", part)
        if m and m[1] in row and (m[2] == "==") != (str(row[m[1]]) == m[3]):
            return False
        m = re.fullmatch(r"startsWith\(matrix\.(\w+),\s*'([^']*)'\)", part)
        if m and m[1] in row and not str(row[m[1]]).startswith(m[2]):
            return False
    return True


def substitute(text, row):
    """A text with the row's matrix values in it, without its comments (they name no input)."""
    text = re.sub(r"\$\{\{ *matrix\.(\w+) *(?:\|\| *'([^']*)' *)?\}\}", lambda m: str(row.get(m[1]) or m[2] or ""), text)
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


def segments(cwd, script, initial):
    """[(folders, text)] of a script: what follows `cd X` on a line, and on the lines that line continues to, runs in X; a
    line that starts with `cd X` moves the rest of the script to X. A folder that only the run knows is any of `initial`."""

    def place(target, fallback):
        t = re.sub(r"^\$\{?\w+\}?/", "", target.strip("\"'"))  # "$ws/tools": a folder of the job's own folder
        return set(fallback) if "$" in t or "`" in t else {posixpath.normpath(posixpath.join(cwd, t))}

    current, carry, out = set(initial), None, []
    for line in script.splitlines():
        active, pos = (carry if carry is not None else current), 0
        for m in CD.finditer(line):
            out.append((active, line[pos:m.start()]))
            active, pos = place(m[1], current), m.end()
            if not line[:m.start()].strip():
                current = active
        out.append((active, line[pos:]))
        carry = active if re.search(r"(\\|&&|\|\||\|)\s*$", line) else None
    return out


def scripts(graph, pieces, levels=2):
    """[(folders, text)] of the scripts that pieces run, and of those that these run (`levels` deep in all). A script runs in
    the folder it was started from; one that a script names is found beside it, or from that folder. Its own file counts as
    read ([(folders, "", path)] pieces carry it), unless it lies in a .github folder, which the job's own inputs cover."""
    out, seen = [], set()
    todo = [(where, text, None) for where, text in pieces]
    for _ in range(levels):
        found = []
        for where, text, beside in todo:
            for m in SCRIPT.finditer(text):
                name = re.sub(r"^\$\{?\w+\}?/", "", m[1])
                places = [posixpath.normpath(posixpath.join(w, name)) for w in where] + [posixpath.normpath(name)]
                if beside:
                    places.append(posixpath.join(beside, posixpath.basename(name)))
                for path in places:
                    if path in graph.paths and (path, tuple(sorted(where))) not in seen:
                        seen.add((path, tuple(sorted(where))))
                        script = "\n".join(l for l in graph.text(path).splitlines() if not l.lstrip().startswith("#"))
                        cwd = sorted(where)[0] if where else posixpath.dirname(path)
                        found += [(w, t, posixpath.dirname(path)) for w, t in segments(cwd, script, where)]
                        out.append((where, "", path))
                        break
        out += [(w, t) for w, t, _ in found]
        todo = found
    return out


def starts(graph, job, row, module):
    """The nodes a part starts from, and the e2e workspaces it runs in."""
    import yaml

    nodes, removed, spaces, bases_used = [], set(), set(), set()
    other = "flutter" if module == "dart" else "dart"
    home = ((job.get("defaults") or {}).get("run") or {}).get("working-directory") or f"rules_{module}"
    folders = {posixpath.normpath(posixpath.join(home, f)) for f in str(row.get("folders") or "").split()}
    spaces |= {f for f in folders if f in graph.workspaces and "/e2e/" in f}
    pieces = [(folders or {home}, substitute(yaml.safe_dump({k: v for k, v in job.items() if k not in ("steps", "strategy")}), row) + "\n" + "\n".join(str(v) for v in row.values()))]
    for step in job.get("steps") or []:
        if not runs_for(step.get("if"), row):
            continue
        cwd = substitute(str(step.get("working-directory") or home), row)
        initial = folders if folders and cwd == home else {cwd}
        pieces.append((initial, substitute(yaml.safe_dump({k: v for k, v in step.items() if k != "run"}, width=10**6), row)))
        pieces += segments(cwd, substitute(str(step.get("run") or ""), row), initial)
    pieces += scripts(graph, pieces)

    def workspaces_in(text):
        for m in re.finditer(r"\b(rules_(dart|flutter)/)?e2e/([a-z0-9_]+)", text):
            for mod in [m[2]] if m[2] else [module, other]:
                if f"rules_{mod}/e2e/{m[3]}" in graph.workspaces:
                    spaces.add(f"rules_{mod}/e2e/{m[3]}")
                    break

    for piece in pieces:
        workspaces_in(piece[1])
        spaces |= {w for w in piece[0] if w in graph.workspaces and "/e2e/" in w}
    # The commands of each e2e workspace it runs (its e2e.yaml), in that workspace, and the scripts they run.
    specs = [({space}, graph.text(space + "/e2e.yaml")) for space in sorted(spaces) if space + "/e2e.yaml" in graph.paths]
    pieces += specs + scripts(graph, specs)
    for piece in pieces:
        where, text = piece[0], piece[1]
        if len(piece) == 3:
            if not piece[2].startswith(".github/") and "/.github/" not in piece[2]:
                nodes.append(("file", piece[2]))
            continue
        bases = {graph.workspace(w + "/x") for w in where} - {""}
        for m in STEP_LABEL.finditer(text):
            found = [n for b in sorted(bases) for n in graph.resolve(m[2], b, None)]
            if found:
                bases_used |= bases
            if m[1]:
                removed |= {n for n in found if n[0] == "pkg"}
            else:
                nodes += found
    for space in sorted(spaces):
        nodes += [("pkg", p) for p in graph.packages if graph.workspace_of(p) == space]
    for space in sorted(spaces | bases_used):
        module_file = space + "/MODULE.bazel"
        nodes.append(("file", module_file))
        nodes += [n for s in re.findall(r"\"([^\"\n]*//[^\"\n]*)\"", graph.text(module_file)) for n in graph.resolve(s, space, None)]
    return [n for n in nodes if n not in removed], spaces


def lacking(graph, inputs, workflows, parts, files, by_hand=None):
    """[(workflow, part, area, an example path, the chain to it)] for each area that a part reads and does not declare.
    by_hand ({path: {label: {"reads": [area]}}}) says what the labels that the check cannot resolve read: every part
    that reaches the path reads those areas too."""
    import fnmatch

    out = []
    for workflow, module in files.items():
        for job_id, job in workflows[workflow]["jobs"].items():
            for row in runner_slots_entries(job):
                part = title(job_id, job, row)
                if part not in parts[workflow]:
                    continue
                nodes, _ = starts(graph, job, row, module)
                read = graph.closure(nodes)
                have = inputs.reads(workflow, part)
                by_area = {}
                for path in sorted(read):
                    by_area.setdefault(inputs.area(path), path)
                    for entry in (by_hand or {}).get(path, {}).values():
                        for area in entry["reads"]:
                            by_area.setdefault(area, path)
                for area, path in sorted(by_area.items()):
                    if area != "*" and not any(fnmatch.fnmatchcase(area, w) for w in have):
                        out.append((workflow, part, area, path, graph.why(path)))
    return out


def hand_problems(found, by_hand):
    """The problems of `by_hand` ({path: {label: {"reads": [area], "why": text}}}) against unresolved() (`found`): each
    label that the check cannot resolve is listed with what it reads, and each entry names one."""
    have = {(path, text) for path, _, text in found}
    out = [f"{path}:{line}: can't resolve the label `{text}`: write it whole, or declare what it names by hand under `by_hand` in ci-inputs.json (its file, the label, the areas it reads)" for path, line, text in found if text not in by_hand.get(path, {})]
    for path, labels in by_hand.items():
        for text, entry in labels.items():
            if (path, text) not in have:
                out.append(f"`by_hand` lists `{text}` in {path}, which is no label there that the check can't resolve")
            if not isinstance(entry, dict) or not isinstance(entry.get("reads"), list) or not entry.get("why"):
                out.append(f"`by_hand` lists `{text}` in {path} without the areas it reads (`reads`, a list) and `why`")
    return out


def runner_slots_entries(job):
    import runner_slots

    return [row or {} for row in (runner_slots.entries(job) or [{}])]


def title(job_id, job, row):
    import runner_slots

    return runner_slots.title(job_id, job, row)


def graph_of(root, files=None):
    """The graph of a tree of git: `files` ({path: "mode blob"}), the index of the checkout when None. The texts of the
    BUILD, .bzl, MODULE.bazel and .bazelignore files come in one call of git."""
    import subprocess

    if files is None:
        files = {}
        listed = subprocess.run(["git", "-C", root, "-c", "core.quotePath=false", "ls-files", "-s", "-z"], check=True, capture_output=True).stdout.decode()
        for line in listed.split("\0"):
            if line:
                meta, path = line.split("\t", 1)
                files[path] = " ".join(meta.split()[:2])
    wanted = {p: m.split()[1] for p, m in files.items() if posixpath.basename(p) in (*BUILD, "MODULE.bazel", ".bazelignore", "e2e.yaml") or posixpath.basename(p).startswith(".bazelrc") or p.endswith((".bzl", ".sh", ".bash", ".py", ".ps1"))}
    blobs = sorted(set(wanted.values()))
    out = subprocess.run(["git", "-C", root, "cat-file", "--batch"], input="\n".join(blobs).encode() + b"\n", check=True, capture_output=True).stdout
    texts, pos = {}, 0
    for blob in blobs:
        end = out.index(b"\n", pos)
        size = int(out[pos:end].split()[2])
        texts[blob] = out[end + 1:end + 1 + size].decode(errors="replace")
        pos = end + 1 + size + 1
    return Graph(list(files), lambda p: texts.get(wanted.get(p), ""))
