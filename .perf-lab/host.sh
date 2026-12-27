#!/bin/bash
# host.sh SHAPE CMD...: the bed from nothing, then CMD in the lab; new.aot = the worker of this commit, plain.aot the same for fresh runs
set -euxo pipefail
s=$1; shift; W=$RUNNER_TEMP/w; mkdir -p $W/lab $W/bed-$s $W/tmp $W/raw; cp .perf-lab/* $W/lab/; n=$([ $s = zulip ] && echo 16 || echo 8)
RUNNER_TEMP=$W/bed-$s TMPDIR=$W/bed-$s python3 $W/lab/lp2.py $s $n 0 c today > $W/raw/bed.log 2>&1 || { tail -c 3000 $W/raw/bed.log; exit 1; }
tail -c 600 $W/raw/bed.log; H=$W/bed-$s/hm; pushd $H/ws/b
bazel --nohome_rc --output_base=$H/ob aquery 'mnemonic("DartAnalyze|DartAnalyzeBig|DartAnalyzerSummary|DartAnalyzerSummaryBig", //big + //low)' --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --@rules_dart//dart:analysis_config=//:analysis_config --output_groups=dart_analyze --include_aspects --output=jsonproto --include_param_files > $H/aq.json
[ -z "${WIDE:-}" ] || bazel --nohome_rc --output_base=$H/ob aquery 'mnemonic("DartAnalyzerSummary|DartAnalyzerSummaryBig", deps(//big))' --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --@rules_dart//dart:analysis_config=//:analysis_config --output_groups=dart_analyze --include_aspects --output=jsonproto --include_param_files > $H/aqall.json
bazel --nohome_rc --output_base=$H/ob shutdown; popd
cp -L $(find -L $H/ob/execroot/_main/bazel-out/*/bin/external -name analyzer_summary.aot | head -1) $W/new.aot; cp $W/new.aot $W/plain.aot; chmod u+w $W/*.aot;
sudo sysctl kernel.perf_event_paranoid=1
if [ -n "${BASE:-}" ]; then  # the worker of the commit before, by a bed of its own that is thrown away
  T=$PWD/rules_dart/dart/private/tools; mv $T $W/tools-new; tar xJf .perf-lab/base-tools.tar.xz; mkdir -p $W/bed-base
  RUNNER_TEMP=$W/bed-base TMPDIR=$W/bed-base python3 $W/lab/lp2.py zulip 1 0 c today > $W/raw/bed-base.log 2>&1 || { tail -c 3000 $W/raw/bed-base.log; exit 1; }
  O=$W/bed-base/hm; (cd $O/ws/b; bazel --nohome_rc --output_base=$O/ob shutdown); cp -L $(find -L $O/ob/execroot/_main/bazel-out/*/bin/external -name analyzer_summary.aot | head -1) $W/base.aot; chmod u+w $W/base.aot
  rm -rf $T; mv $W/tools-new $T; chmod -R u+w $W/bed-base; rm -rf $W/bed-base
fi
 sha256sum $W/*.aot; df -h $W; free -g
export TMPDIR=$W/tmp; cd $W; "$@" 2>&1 | tee $W/raw/out.log | { grep -v "^ .*\.dart:" || true; } | cut -c1-600
cp $W/*.log $W/raw/ 2>/dev/null || true; cat $W/*.log 2>/dev/null | cut -c1-900 || true
