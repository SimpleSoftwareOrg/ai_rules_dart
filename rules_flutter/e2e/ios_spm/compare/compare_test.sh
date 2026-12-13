#!/usr/bin/env bash
# Tests compare.sh on the checked-in descriptions (stock's and the rules-built app's) and on fixtures made
# from the rules-built one: a missing plugin class, resource bundle, framework or privacy manifest fails and
# is named; an allow-listed difference passes; a stale entry, an entry without a reason or with a reason
# that is no heading of docs/ fails. Needs no Mac and no Flutter.
#
#   compare_test.sh <compare.sh> <stock description> <rules description> <allow-list> <docs directory | ->
set -o errexit -o nounset -o pipefail
compare="$1" stock="$2" rules="$3" allow="$4" docs="$5"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
page="docs/swiftpm-model"".md"
tab="$(printf '\t')"
fails=0
bad() { echo "FAIL $*"; fails=$((fails + 1)); }

# run <name> <rules description> <allow-list>: exit code in $rc, outputs in $work/<name>.{out,err}
run() { rc=0; bash "$compare" "$stock" "$2" "$3" "$docs" > "$work/$1.out" 2> "$work/$1.err" || rc=$?; }
# fails_with <name> <rules description> <allow-list> <text on stderr>
fails_with() {
  run "$1" "$2" "$3"
  [ "$rc" = 1 ] || bad "$1: exit $rc, want 1"
  grep -q -F -- "$4" "$work/$1.err" || bad "$1: stderr does not show '$4': $(cat "$work/$1.err")"
}
# without <name> <pattern>: a copy of the rules-built description without the lines that match.
without() { { grep -v -E "$2" "$rules" || true; } > "$work/$1.txt"; cmp -s "$rules" "$work/$1.txt" && bad "$1: '$2' matches nothing in the description"; return 0; }

# The checked-in pair passes, and the stock description against itself would need no entry at all.
run pair "$rules" "$allow"
[ "$rc" = 0 ] || bad "the checked-in descriptions do not pass: $(cat "$work/pair.err")"
: > "$work/empty.tsv"
fails_with strict "$rules" "$work/empty.tsv" 'not allowed'
run same "$stock" "$work/empty.tsv"
[ "$rc" = 0 ] || bad "stock's description against itself fails: $(cat "$work/same.err")"

# A plugin, a bundle, a framework, a manifest of the app that is gone. (Not in stock's description either
# way: the stock lines of the two Firebase plugins are the ones the rules-built app must keep.)
without class '^FLTFirebaseMessagingPlugin'"$tab"
# Stock's line of it is listed (its image differs), so the entry for the rules-built line is what goes stale.
fails_with class "$work/class.txt" "$allow" 'FLTFirebaseMessagingPlugin[[:space:]]app) matches no difference: stale'
without bundle '^Firebase_FirebaseCore\.bundle$'
fails_with bundle "$work/bundle.txt" "$allow" 'not allowed: -Firebase_FirebaseCore.bundle'
without framework '^\./Frameworks/Flutter\.framework/Flutter'"$tab"
fails_with framework "$work/framework.txt" "$allow" 'Flutter\.framework/Flutter[[:space:]]macho archs=arm64 links=) matches no difference: stale'
without privacy '^Promises_FBLPromises\.bundle/PrivacyInfo\.xcprivacy'
fails_with privacy "$work/privacy.txt" "$allow" 'not allowed: -Promises_FBLPromises.bundle/PrivacyInfo.xcprivacy'

# A line only in the rules-built description.
{ cat "$rules"; } | sed -e 's|^nanopb_nanopb\.bundle$|nanopb_nanopb.bundle\nextra.bundle|' > "$work/added.txt"
fails_with added "$work/added.txt" "$allow" 'not allowed: +extra.bundle'

# An allow-listed difference passes: the pair above is that; one more entry for a removed
# bundle makes a removed bundle pass.
{ cat "$allow"; printf 'bundles\t-\tFirebase_FirebaseCore\\.bundle\t%s#the-simulator-architectures\n' "$page"; } > "$work/allow_core.tsv"
run allowed "$work/bundle.txt" "$work/allow_core.tsv"
[ "$rc" = 0 ] || bad "an allow-listed difference fails: $(cat "$work/allowed.err")"

# Stale: the entry of a difference that is not there; the same entry against the checked-in pair.
fails_with stale "$rules" "$work/allow_core.tsv" 'stale'
# Reasons.
{ cat "$allow"; printf 'bundles\t-\tFirebase_FirebaseCore\\.bundle\n' "$page"; } > "$work/allow_noreason.tsv"
fails_with noreason "$work/bundle.txt" "$work/allow_noreason.tsv" 'no reason'
{ cat "$allow"; printf 'bundles\t-\tFirebase_FirebaseCore\\.bundle\tbecause\n' "$page"; } > "$work/allow_prose.tsv"
fails_with prose "$work/bundle.txt" "$work/allow_prose.tsv" 'must be <file>.md#<heading>'
if [ "$docs" != - ]; then
{ cat "$allow"; printf 'bundles\t-\tFirebase_FirebaseCore\\.bundle\t%s#no-such-heading\n' "$page"; } > "$work/allow_anchor.tsv"
fails_with anchor "$work/bundle.txt" "$work/allow_anchor.tsv" 'not a heading'
{ cat "$allow"; printf 'bundles\t-\tFirebase_FirebaseCore\\.bundle\tdocs/no-such-page.md#a\n' "$page"; } > "$work/allow_page.tsv"
fails_with page "$work/bundle.txt" "$work/allow_page.tsv" 'not a heading'
fi
{ cat "$allow"; printf 'nothing\t-\tx\t%s#the-simulator-architectures\n' "$page"; } > "$work/allow_section.tsv"
fails_with section "$rules" "$work/allow_section.tsv" 'unknown section'

# Usage errors are not a mismatch.
rc=0; bash "$compare" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || bad "no argument: exit $rc, want 2"
rc=0; bash "$compare" "$work/none" "$rules" "$allow" "$docs" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || bad "a missing file: exit $rc, want 2"

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "compare_test: ok"
