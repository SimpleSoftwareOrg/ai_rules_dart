# runner-budget.jq: the arithmetic of .github/runner-budget.sh. Input: {"workflows": {FILE: WORKFLOW}, "config": CONFIG}.
# Every job on a GitHub-hosted runner must sit in a job-level concurrency group. GitHub runs at most one job of a group at a time and a
# job that waits for its group is `pending`: it holds no runner. So the jobs this repository can run at once are at most the distinct
# values its groups can take. The values come from evaluating each group expression (a small subset of GitHub's expression language)
# for every event, every leg of the matrix and, for a matrix built at run time, every leg index up to 256 with unknown matrix values.
# A value that depends on anything else (a ref, a run id, an input, an output) is unbounded, and that fails. Such a value may choose an
# entry of a list that stands in the expression (the slots of CI, runner_slots.py): then each entry counts.
# UNLIMITED MODE (config.unlimited, from runner-slots.json "unlimited"): a group that ends with the suffix of runner_slots.py
# (SUFFIX: the run, the job, the leg) is a group of the job's own. Such jobs are not counted: only GitHub's concurrency limit
# of the organization holds for them. Every other job is counted as before, against the caps; the suffix fails when the mode
# is off.

def SUFFIX: "${{ format('-u{0}-{1}-{2}', github.run_id, github.job, strategy.job-index) }}";

def U: "\u0000unknown";
def UF: "\u0000falsy";
def truthy: . != false and . != null and . != 0 and . != "" and . != UF;
def str: if . == null then "" elif type == "string" then . elif type == "boolean" or type == "number" then tostring else tojson end;
def lower: if type == "string" then ascii_downcase else . end;
def num: if type == "number" then . elif type == "string" then (tonumber? // null) elif . == true then 1 elif . == false then 0 elif . == null then 0 else null end;

def tokens:
  . as $s
  | [scan("\\s*('(?:[^']|'')*'|-?[0-9]+(?:\\.[0-9]+)?|&&|\\|\\||==|!=|<=|>=|<|>|!|\\(|\\)|,|\\[|\\]|[A-Za-z_][A-Za-z0-9_.*-]*)") | .[0]]
  | if (map(gsub("\\s"; "")) | join("")) != ($s | gsub("\\s"; "")) then error("cannot read the expression: " + $s) else . end;

def lookup($x; $c):
  if $x == "github.event_name" then [$c.event]
  elif $x == "strategy.job-index" then [$c.index]
  elif $x == "strategy.job-total" then (if $c.total == null then [U] else [$c.total] end)
  elif $x == "matrix" then (if $c.row == null then [U] else [$c.row] end)
  elif ($x | startswith("matrix.")) then
    (if $c.row == null then [U] else [$c.row | getpath($x[7:] | split("."))] end)
  else [U] end;

def compare($op; $a; $b):
  if $a == U or $b == U or $a == UF or $b == UF then [true, false]
  elif $op == "==" or $op == "!=" then
    (if ($a | type) == "string" and ($b | type) == "string" then ($a | ascii_downcase) == ($b | ascii_downcase)
     elif ($a | type) == ($b | type) then $a == $b
     else ($a | num) as $x | ($b | num) as $y | $x != null and $x == $y end) as $eq
    | [if $op == "==" then $eq else ($eq | not) end]
  else
    ($a | num) as $x | ($b | num) as $y
    | if $x == null or $y == null then [false]
      elif $op == "<" then [$x < $y] elif $op == ">" then [$x > $y] elif $op == "<=" then [$x <= $y] else [$x >= $y] end
  end;

def call($f; $args):
  ($f | ascii_downcase) as $f
  | if ($args | length) == 0 then [U]
    else [$args | combinations] | map(
      . as $a
      | if any(.[]; . == U or . == UF) then (if ($f | IN("endswith", "startswith", "contains")) then (true, false) else U end)
        elif $f == "format" then
          reduce range(1; $a | length) as $i ($a[0] | str; split("{\($i - 1)}") | join($a[$i] | str))
        elif $f == "endswith" then ($a[0] | str | ascii_downcase) | endswith($a[1] | str | ascii_downcase)
        elif $f == "startswith" then ($a[0] | str | ascii_downcase) | startswith($a[1] | str | ascii_downcase)
        elif $f == "contains" then
          (if ($a[0] | type) == "array" then any($a[0][]; (. | lower) == ($a[1] | lower))
           else ($a[0] | str | ascii_downcase) | contains($a[1] | str | ascii_downcase) end)
        elif $f == "fromjson" and ($a[0] | type) == "string" then ($a[0] | fromjson? // U)
        elif $f == "tojson" then ($a[0] | tojson)
        else U end)
    end
  | unique;

def expr($t; $p; $c):
  def primary($p):
    def index($q; $v):
      if $t[$q] == "[" then expr($t; $q + 1; $c) as $r
        | if $t[$r.p] != "]" then error("missing ]")
          else index($r.p + 1; [$v[] as $of | $r.v[] as $key
            | if ($of | type) == "object" and $key == U then $of[]
              elif ($of | type) == "object" and ($key | type) == "string" then $of[$key]
              elif ($of | type) == "array" and ($key | type) == "number" then $of[$key]
              # An unknown index gives one of the entries of a known list, or nothing.
              elif ($of | type) == "array" and $key == U then ($of[], null)
              else U end]) end
      else {v: $v, p: $q} end;
    $t[$p] as $x
    | if $x == null then error("expression ends early")
      elif $x == "(" then expr($t; $p + 1; $c) as $r
        | if $t[$r.p] != ")" then error("missing )") else index($r.p + 1; $r.v) end
      elif $x == "!" then primary($p + 1) as $r | {v: ([$r.v[] | if . == U then (true, false) else (truthy | not) end] | unique), p: $r.p}
      elif ($x | startswith("'")) then {v: [$x[1:-1] | gsub("''"; "'")], p: ($p + 1)}
      elif ($x | test("^-?[0-9]")) then {v: [$x | tonumber], p: ($p + 1)}
      elif $x == "true" then {v: [true], p: ($p + 1)}
      elif $x == "false" then {v: [false], p: ($p + 1)}
      elif $x == "null" then {v: [null], p: ($p + 1)}
      elif $t[$p + 1] == "(" then
        def args($q; $acc):
          if $t[$q] == ")" then {list: $acc, p: ($q + 1)}
          else expr($t; $q; $c) as $a
            | if $t[$a.p] == "," then args($a.p + 1; $acc + [$a.v])
              elif $t[$a.p] == ")" then {list: ($acc + [$a.v]), p: ($a.p + 1)}
              else error("bad arguments of " + $x) end
          end;
        args($p + 2; []) as $r | index($r.p; call($x; $r.list))
      else
        index($p + 1; lookup($x; $c))
      end;
  def comparison($p):
    primary($p) as $l
    | if ($t[$l.p] | IN("==", "!=", "<", ">", "<=", ">=")) then
        $t[$l.p] as $op | primary($l.p + 1) as $r
        | {v: ([$l.v[] as $a | $r.v[] as $b | compare($op; $a; $b)[]] | unique), p: $r.p}
      else $l end;
  def conj($p):
    comparison($p) as $l
    | if $t[$l.p] == "&&" then conj($l.p + 1) as $r
        | {v: ([$l.v[] | if . == U then (UF, $r.v[]) elif truthy then $r.v[] else . end] | unique), p: $r.p}
      else $l end;
  def disj($p):
    conj($p) as $l
    | if $t[$l.p] == "||" then disj($l.p + 1) as $r
        | {v: ([$l.v[] | if . == U then (U, $r.v[]) elif truthy then . else $r.v[] end] | unique), p: $r.p}
      else $l end;
  disj($p);

def evaluate($c):
  (tokens) as $t | expr($t; 0; $c) as $r
  | if $r.p != ($t | length) then error("cannot read past token \($r.p): " + .) else $r.v | map(if . == UF then U else . end) | unique end;

# value: the possible values of a workflow value: a whole `${{ }}` keeps its type, a template is a string
def value($c):
  if type != "string" then [.]
  elif test("^\\s*\\$\\{\\{.*\\}\\}\\s*$"; "s") and ([match("\\$\\{\\{"; "g")] | length) == 1 then
    capture("^\\s*\\$\\{\\{(?<e>.*)\\}\\}\\s*$"; "s").e | evaluate($c)
  else
    [splits("(?=\\$\\{\\{)|(?<=\\}\\})")]
    | map(if startswith("${{") then (ltrimstr("${{") | rtrimstr("}}") | evaluate($c) | map(if . == U then U else str end)) else [.] end)
    | [combinations] | map(if any(.[]; . == U) then U else join("") end) | unique
  end;

def rows:
  if . == null then [{}]
  elif type != "object" then null
  else
    (del(.include, .exclude)) as $axes
    | if any($axes[]; type != "array") or ((.include // []) | type) != "array" or ((.exclude // []) | type) != "array" then null
      else
        ($axes | keys) as $keys
        | (if ($keys | length) == 0 then []
           else reduce $keys[] as $k ([{}]; [.[] as $r | $axes[$k][] | $r + {($k): .}]) end) as $base
        | (.exclude // []) as $ex
        | ($base | map(select(. as $r | any($ex[]; . as $e | all($e | keys[]; $r[.] == $e[.])) | not))) as $kept
        | reduce (.include // [])[] as $inc ($kept;
            . as $all
            | ([$keys[] | . as $k | select($inc | has($k))]) as $own
            | if ($keys | length) > 0 and any($all[]; . as $r | all($own[]; $r[.] == $inc[.]))
              then map(. as $r | if all($own[]; $r[.] == $inc[.]) then $inc + $r else . end)
              else . + [$inc] end)
      end
  end;

def runner:
  if . == U then "unknown"
  elif type == "string" then
    (if test("^macos-(latest|1[3-9]|2[0-9])(-intel)?$") then "macos"
     elif test("^(ubuntu-(latest|slim|2[0-9]\\.04(-arm)?)|windows-(latest|20[0-9][0-9]|11-arm))$") then "linux"
     elif . == "self-hosted" then "self"
     else "nonstandard" end)
  elif type == "array" then (if any(.[]; . == "self-hosted") then "self" elif length == 1 then (.[0] | runner) else "nonstandard" end)
  else "nonstandard" end;

def triggers:
  (.on // .["true"] // {}) | if type == "string" then [.] elif type == "array" then . else keys end;

.config as $cfg
| ($cfg.events // ["pull_request", "merge_group", "push", "workflow_dispatch", "schedule", "workflow_run", "workflow_call",
                    "issues", "issue_comment", "pull_request_review", "release"]) as $all
| [.workflows | to_entries[] | .key as $file | .value as $w
   | ($w | triggers) as $on
   | (if ($on | index("workflow_call")) then $all else $on end) as $events
   | ($w.jobs // {}) | to_entries[] | .key as $job | .value as $j | "\($file)#\($job)" as $id
   | ($j.concurrency | if type == "string" then {group: .} else . end) as $conc
   | if $j.uses then
       (if ($j.uses | startswith("./")) then empty
        else ($cfg.external[$id] // null) as $x
          | ([$events[] as $e | $conc.group // empty | value({event: $e, index: 0, total: 1, row: {}})[]] | unique) as $groups
          | if $x == null then {id: $id, error: "calls \($j.uses), a workflow outside this repository: give its jobs at once in runner-budget.json external"}
            elif ($groups | length) == 0 then {id: $id, error: "calls a workflow outside this repository without a job-level concurrency group"}
            elif ($groups | index(U)) then {id: $id, error: "its concurrency group can take unbounded values: \($conc.group)"}
            else {id: $id, external: [$groups[] | {group: ., linux: ($x.linux // 0), macos: ($x.macos // 0), why: $x.why}]} end
        end)
     else
       ($j.strategy.matrix | rows) as $rows
       | (if $rows == null then [range(0; 256) | {index: ., total: null, row: null}]
          else [$rows | to_entries[] | {index: .key, total: ($rows | length), row: .value}] end) as $legs
       | [$events[] as $e | $legs[] | . + {event: $e}] as $ctx
       | [$ctx[] as $c
          | ([$j["runs-on"] | value($c)[] | runner] | unique) as $found
          | (if ($found | index("unknown")) then ($cfg.runs_on[$id] // ["unknown"]) else $found end) as $os
          | {os: $os, groups: (if $conc.group == null or ($os - ["self"] | length) == 0 then [] else [$conc.group | value($c)[]] end)}
         ] as $pairs
       | ([$pairs[].os[]] | unique) as $os
       | ([$pairs[].groups[]] | unique) as $groups
       | if ($os | index("unknown")) then {id: $id, error: "runs-on depends on something this check cannot read: give its runners in runner-budget.json runs_on"}
         elif ($os | index("nonstandard")) then {id: $id, error: "runs-on names a runner that is not a standard GitHub-hosted one (zero spend: no larger runner)"}
         elif ($os - ["self"] | length) == 0 then {id: $id, os: [], groups: [], pairs: []}
         elif $conc.group == null then {id: $id, error: "runs on GitHub-hosted runners without a job-level concurrency group"}
         elif $cfg.unlimited and ($conc.group | type) == "string" and ($conc.group | endswith(SUFFIX)) then
           (if $conc.queue != "max" then {id: $id, error: "a budget group needs queue: max, or a pending job of it is cancelled by the next one"}
            else {id: $id, os: ($os - ["self"]), unlimited: true} end)
         elif ($groups | index(U)) then {id: $id, error: "its concurrency group can take unbounded values: \($conc.group)"}
         elif (($groups | any(startswith("rb-"))) and ($conc.queue != "max") and (($cfg.replace_pending // []) | index($id) | not))
         then {id: $id, error: "a budget group needs queue: max, or a pending job of it is cancelled by the next one"}
         else {id: $id, os: ($os - ["self"]), groups: $groups, pairs: [$pairs[] | {os: (.os - ["self"]), groups}]} end
     end]
| . as $jobs
| [$jobs[] | select(.error)] as $errors
| (reduce ($jobs[] | select(.pairs) | .id as $id | .pairs[] | .os as $os | .groups[] | {g: ., os: $os, id: $id}) as $x ({};
    .[$x.g] = {os: ((.[$x.g].os // []) + $x.os | unique), ids: ((.[$x.g].ids // []) + [$x.id] | unique)})) as $slots
| ([$jobs[] | select(.external) | .external[]] | group_by(.group)
   | map({id: .[0].group, linux: (map(.linux) | max), macos: (map(.macos) | max), why: (map(.why) | unique | join("; "))})) as $ext
| def pool: if startswith("rb-") then (split("-")[1]) else "other" end;
  def count($os): [$slots | to_entries[] | select(.value.os | index($os))] | length;
  def poolcount($p; $os): [$slots | to_entries[] | select((.key | pool) == $p and (.value.os | index($os)))] | length;
  ([$slots | keys[] | pool] | unique) as $pools
| (count("linux") + ([$ext[].linux] | add // 0)) as $linux
| (count("macos") + ([$ext[].macos] | add // 0)) as $macos
| [ "Runner budget: every GitHub-hosted job takes one value of a job-level concurrency group; a group runs one job at a time and its",
    "pending jobs hold no runner, so the jobs at once are at most the distinct group values. Caps: Linux side (Ubuntu and Windows) \($cfg.caps.linux), macOS \($cfg.caps.macos).",
    "",
    "job | runners | group values",
    ($jobs[] | select(.pairs) | "\(.id) | \(.os | join("+") | if . == "" then "self-hosted only" else . end) | \(.groups | length): \(.groups | if length > 4 then (.[0:3] + ["...", .[-1]]) else . end | join(" "))"),
    ($jobs[] | select(.unlimited) | "\(.id) | \(.os | join("+")) | a group of each job's own (unlimited mode)"),
    ($ext[] | "external group \(.id) | one call at a time | linux \(.linux), macos \(.macos): \(.why)"),
    "",
    ($pools[] as $p | "pool \($p): linux \(poolcount($p; "linux"))\($cfg.pools[$p].linux // null | if . then " (cap \(.))" else "" end), macos \(poolcount($p; "macos"))\($cfg.pools[$p].macos // null | if . then " (cap \(.))" else "" end)"),
    (if $cfg.unlimited then "UNLIMITED MODE (runner-slots.json): \([$jobs[] | select(.unlimited)] | length) jobs take a group of their own and are not counted here; only GitHub's concurrency limit of the organization holds for them. The counts below are the jobs that keep a group: releases, their gates, the agents and the self-hosted Mac's routing." else empty end),
    "Linux side: \([$pools[] as $p | poolcount($p; "linux") | tostring] + [$ext[] | select(.linux > 0) | .linux | tostring] | join(" + ")) = \($linux) of \($cfg.caps.linux)",
    "macOS: \([$pools[] as $p | poolcount($p; "macos") | tostring] + [$ext[] | select(.macos > 0) | .macos | tostring] | join(" + ")) = \($macos) of \($cfg.caps.macos)",
    "",
    ($errors[] | "FAIL \(.id): \(.error)"),
    (if $linux > $cfg.caps.linux then "FAIL: \($linux) Linux-side jobs at once is over the cap of \($cfg.caps.linux)" else empty end),
    (if $macos > $cfg.caps.macos then "FAIL: \($macos) macOS jobs at once is over the cap of \($cfg.caps.macos)" else empty end),
    ($pools[] as $p | ["linux", "macos"][] as $os | ($cfg.pools[$p][$os] // null) as $cap
      | select($cap != null and poolcount($p; $os) > $cap) | "FAIL: pool \($p) holds \(poolcount($p; $os)) \($os) jobs at once, over its cap of \($cap)")
  ] | .[]
