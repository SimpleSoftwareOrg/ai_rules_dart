#!/usr/bin/env bash
# Compares the description of the app stock `flutter build ios` makes (../expected_description.txt) with
# the description of the app the rules make from the same plugins (rules_description.txt), section by
# section: embedded frameworks, registered classes, resource bundles, privacy manifests. Every line that
# is in one and not in the other must be on the allow-list, and every entry of the allow-list must name a
# difference that exists and give its reason as a section of a page under docs/.
#
#   compare.sh <stock description> <rules description> <allow-list> <docs directory | ->
#
# With `-` for the docs directory the form of each reason is checked but not that the heading exists (the
# Bazel test cannot read a Markdown file: CI treats Markdown as inert). Run it with the directory to check them.
#
# Allow-list: lines of `section<TAB>side<TAB>pattern<TAB>reason`; `#` starts a comment line.
#   section  frameworks | classes | bundles | manifests
#   side     `-` (only in stock's description) or `+` (only in the rules-built one)
#   pattern  an extended regular expression that must match a whole line of that section
#   reason   `docs/<file>.md#<heading anchor>`, a heading of a file in the docs directory
# Exits 0 when the apps agree but for the listed differences, 1 otherwise, 2 on a usage error.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

if [ "$#" -ne 4 ]; then
  echo "usage: compare.sh <stock description> <rules description> <allow-list> <docs directory>" >&2
  exit 2
fi
stock="$1" rules="$2" allow="$3" docs="$4"
for f in "$stock" "$rules" "$allow"; do
  [ -f "$f" ] || { echo "compare: no such file: $f" >&2; exit 2; }
done
[ "$docs" = - ] || [ -d "$docs" ] || { echo "compare: no such directory: $docs" >&2; exit 2; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tab="$(printf '\t')"
fails=0
bad() { echo "compare: $*" >&2; fails=$((fails + 1)); }

# section <description> <heading prefix>: the lines under the heading.
section() { awk -v h="## $2" 'index($0, "## ") == 1 { on = (index($0, h) == 1); next } on' "$1"; }
heading() {
  case "$1" in
    frameworks) echo "embedded frameworks" ;;
    classes) echo "registered classes" ;;
    bundles) echo "resource bundles" ;;
    manifests) echo "privacy manifests" ;;
    *) return 1 ;;
  esac
}

# The anchor of a heading as GitHub makes it: lower case, punctuation gone, spaces as hyphens.
has_anchor() {
  local file="$docs/${1#docs/}" anchor="${1#*#}"; file="${file%%#*}"
  [ -f "$file" ] || return 1
  grep -E '^#+ ' "$file" | sed -E 's/^#+ +//' | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g' | grep -q -x -F -- "$anchor"
}

# The allow-list, without comments.
grep -v -E '^[[:space:]]*(#|$)' "$allow" > "$work/allow.tsv" || true
n=0
while IFS="$tab" read -r sec side pattern reason extra; do
  n=$((n + 1))
  where="allow-list entry $n ($sec $side $pattern)"
  heading "$sec" > /dev/null || { bad "$where: unknown section"; continue; }
  case "$side" in - | +) ;; *) bad "$where: the side is - or +"; continue ;; esac
  [ -z "${extra:-}" ] || bad "$where: more than four fields"
  [ -n "${reason:-}" ] || { bad "$where: no reason"; continue; }
  case "$reason" in
    *.md#?*) [ "$docs" = - ] || has_anchor "$reason" || bad "$where: the reason $reason is not a heading of a file in docs/" ;;
    *) bad "$where: the reason must be <file>.md#<heading> in docs/, not '$reason'" ;;
  esac
done < "$work/allow.tsv"

: > "$work/used.txt"
for sec in frameworks classes bundles manifests; do
  h="$(heading "$sec")"
  section "$stock" "$h" | sort -u > "$work/stock.txt"
  section "$rules" "$h" | sort -u > "$work/rules.txt"
  [ -s "$work/stock.txt" ] || bad "$sec: stock's description has no '$h' section"
  [ -s "$work/rules.txt" ] || bad "$sec: the rules-built description has no '$h' section"
  { comm -23 "$work/stock.txt" "$work/rules.txt" | sed "s/^/-$tab/"; comm -13 "$work/stock.txt" "$work/rules.txt" | sed "s/^/+$tab/"; } > "$work/diff.txt"
  while IFS="$tab" read -r side line; do
    [ -n "$side" ] || continue
    hit=""
    i=0
    while IFS="$tab" read -r asec aside apattern _; do
      i=$((i + 1))
      [ "$asec" = "$sec" ] && [ "$aside" = "$side" ] || continue
      if printf '%s\n' "$line" | grep -q -E -x -- "$apattern"; then hit=1; echo "$i" >> "$work/used.txt"; fi
    done < "$work/allow.tsv"
    [ -n "$hit" ] || bad "$sec: not allowed: $side$line"
  done < "$work/diff.txt"
done

# An entry that matches no difference is stale.
i=0
while IFS="$tab" read -r sec side pattern _; do
  i=$((i + 1))
  grep -q -x -- "$i" "$work/used.txt" || bad "allow-list entry $i ($sec $side $pattern) matches no difference: stale"
done < "$work/allow.tsv"

if [ "$fails" -gt 0 ]; then
  cat >&2 <<MSG

compare: $fails problem(s). A '-' line is in stock's app and missing from the rules-built one; a '+' line is
only in the rules-built one. Fix the rules, or (if it is by design) add it to the allow-list with a reason
in docs/.
MSG
  exit 1
fi
echo "compare: the rules-built app is stock's app but for the $(sort -u "$work/used.txt" | wc -l | tr -d ' ') listed differences"
