#!/usr/bin/env bash
# The table "Gradle plugins" of rules_flutter/docs/android-model.md against `rdfKnownPlugins` of
# model.init.gradle: the rows that say built or ignored name exactly the list's entries, and no row
# that says refused names a class the list accepts. A pre-commit hook (CI's file scope keeps Markdown
# out of Bazel targets); offline, a second.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
module="$(cd "$here/../../../.." && pwd)"
script="$module/flutter/private/android_model/tools/model.init.gradle"
doc="$module/docs/android-model.md"
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }

# The list: the quoted entries between `ext.rdfKnownPlugins = [` and `]`, comments left out.
known="$(awk '/^ext\.rdfKnownPlugins = \[/ {f = 1; next} f && /^\]/ {exit} f {sub(/\/\/.*/, ""); print}' "$script" |
  { grep -o "'[^']*'" || true; } | tr -d "'" | sort -u)"
[ -n "$known" ] || bad "model.init.gradle has no entries in ext.rdfKnownPlugins = [ ... ]"

# The table: the rows under `### Gradle plugins` up to the next heading, header and rule left out.
rows="$(awk '/^### Gradle plugins$/ {f = 1; next} f && /^#/ {exit} f && /^\|/ {print}' "$doc" | tail -n +3)"
[ -n "$rows" ] || bad "android-model.md has no table under ### Gradle plugins"

accepted=""
refused=""
while IFS= read -r row; do
  [ -n "$row" ] || continue
  classes="$(printf '%s\n' "$row" | awk -F'|' '{print $3}' | { grep -o '`[^`]*`' || true; } | tr -d '`')"
  kind="$(printf '%s\n' "$row" | awk -F'|' '{print $4}' | sed -e 's/^ *//' -e 's/[: ].*//')"
  case "$kind" in
    built | ignored) accepted="$accepted$classes"$'\n' ;;
    refused) refused="$refused$classes"$'\n' ;;
    *) bad "a row says neither built, ignored nor refused: $row" ;;
  esac
done <<<"$rows"
accepted="$(printf '%s' "$accepted" | grep -v '^$' | sort -u || true)"

while IFS= read -r cls; do
  if [ -n "$cls" ]; then bad "rdfKnownPlugins has $cls; the docs table does not have it as built or ignored"; fi
done < <(comm -23 <(printf '%s\n' "$known") <(printf '%s\n' "$accepted"))
while IFS= read -r cls; do
  if [ -n "$cls" ]; then bad "the docs table has $cls as built or ignored; rdfKnownPlugins does not have it"; fi
done < <(comm -13 <(printf '%s\n' "$known") <(printf '%s\n' "$accepted"))

# A refused class matches no entry: neither the same name nor a prefix that ends with ".".
while IFS= read -r cls; do
  [ -n "$cls" ] || continue
  while IFS= read -r k; do
    case "$k" in
      *.) case "$cls" in "$k"*) bad "the docs table refuses $cls; rdfKnownPlugins accepts it ($k)" ;; esac ;;
      *) if [ "$cls" = "$k" ]; then bad "the docs table refuses $cls; rdfKnownPlugins accepts it"; fi ;;
    esac
  done <<<"$known"
done <<<"$refused"

if [ "$fails" -gt 0 ]; then
  echo "gradle_plugins_doc_test: $fails failure(s)"
  exit 1
fi
echo "gradle_plugins_doc_test: $(printf '%s\n' "$known" | wc -l | tr -d ' ') entries, the docs table agrees"
