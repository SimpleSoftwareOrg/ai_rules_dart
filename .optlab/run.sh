#!/usr/bin/env bash
# L7 parity-windows: the Windows desktop bundle of the same app from the rules (main, `flutter_windows_app` over the
# `flutter create` runner) and from stock `flutter build windows` (Flutter 3.47.7, the rules' default line), release
# (-c opt vs --release) and debug (-c dbg vs --debug): tree and bytes, PE properties of the runner exe and every DLL
# (lib/wincmp.py: subsystem, DllCharacteristics (ASLR, DEP, CFG), imports (CRT), debug directory (PDB), resources (icon,
# version, manifest), build paths inside), and whether each app starts (window, DPI awareness, icon, working set).
# Apps: ptmpl (the template) and pplug (url_launcher, path_provider, shared_preferences, package_info_plus; its main writes
# what the plugins return). Round 2: PYTHONIOENCODING (a manifest BOM broke round 1's print), shlwapi.lib added to the runner's
# link (round 1: url_launcher_windows fails with LNK2019 __imp_UrlUnescapeA, #455), so the plugin app links. Later sections: the default fastbuild bundle, and a second -c opt build of ptmpl in another
# output base (same bytes?).
set -uo pipefail
export MSYS2_ARG_CONV_EXCL="*"
for v in BASE HEAD GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; { command -v python3 > /dev/null && python3 -c 1 2> /dev/null; } || PY=python
export PY PYTHONIOENCODING=utf-8
. "$HEAD/.optlab/sections.sh"
export SECTION_LIMIT=900 SMOKE_LIMIT=120
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
E2="$HEAD/rules_flutter/e2e"; F=C:/f; S=C:/s; FL="$F/bin/flutter.bat"
export START=$SECONDS
cat >> ~/.bazelrc <<R
common --repository_cache=C:/rc
build --disk_cache=C:/dc
common --noshow_progress
common --color=no
common --http_timeout_scaling=2
R

check() {
  $PY -m py_compile "$L/wincmp.py"; test -d "$E2/windows_example"; which cl.exe link.exe 2> /dev/null || true; $PY --version; uname -a
}
setup() {
  local t=$SECONDS
  $PY -m pip install -q pefile 2>&1 | tail -2
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  git -C "$F" checkout -q -b stable # a tag clone is on no channel (master's feature defaults); stable as an install has
  last 2 "$FL" config --no-analytics; last 1 "$FL" --disable-analytics || true
  last 4 "$FL" --version; last 3 "$FL" precache --windows; echo "Flutter: $((SECONDS - t)) s"; t=$SECONDS
  mkdir -p "$S"; cd "$S"
  last 3 "$FL" create --platforms=windows --project-name ptmpl ptmpl
  last 3 "$FL" create --platforms=windows --project-name pplug pplug
  cd "$S/pplug"; last 5 "$FL" pub add url_launcher path_provider shared_preferences package_info_plus
  cp "$HEAD/.optlab/plug_main.dart" lib/main.dart
  last 3 "$FL" pub get
  cat windows/flutter/generated_plugin_registrant.cc; cat windows/flutter/generated_plugins.cmake | grep -v '^#' || true
  grep -A3 '^version\|url_launcher\|package_info_plus' pubspec.yaml || true
  echo "apps: $((SECONDS - t)) s"
  mkws ptmpl '"@deps//:flutter", "@deps//:cupertino_icons"'
  mkws pplug '"@deps//:flutter", "@deps//:cupertino_icons", "@deps//:url_launcher", "@deps//:path_provider", "@deps//:shared_preferences", "@deps//:package_info_plus"'
  ls "$E2/pplug" "$E2/pplug/windows/runner"
}
mkws() { # NAME DEPS: a Bazel workspace beside e2e/windows_example from the stock project (lib, pubspec, windows/ as created)
  local w="$E2/$1"; mkdir -p "$w"
  cp -r "$S/$1/lib" "$S/$1/pubspec.yaml" "$S/$1/pubspec.lock" "$w/"
  mkdir -p "$w/windows/flutter"; cp -r "$S/$1/windows/runner" "$w/windows/"; cp "$S/$1/windows/CMakeLists.txt" "$w/windows/"
  cp "$S/$1"/windows/flutter/generated_plugin* "$S/$1/windows/flutter/CMakeLists.txt" "$w/windows/flutter/" # not ephemeral/ (symlinks)
  cp "$E2/windows_example/.bazelversion" "$w/"
  printf 'common --repository_cache=C:/rc\nbuild --disk_cache=C:/dc\ncommon --noshow_progress\ncommon --color=no\ncommon --http_timeout_scaling=2\n' > "$w/.bazelrc"
  sed "s/rules_flutter_windows_example/$1/" "$E2/windows_example/MODULE.bazel" > "$w/MODULE.bazel"
  cat > "$w/BUILD.bazel" <<B
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")

exports_files(["pubspec.lock"])

flutter_application(
    name = "app_flutter",
    package_name = "$1",
    main = "lib/main.dart",
    deps = [$2],
)

flutter_windows_app(
    name = "app",
    app_name = "$1",
    application = ":app_flutter",
    target_compatible_with = ["@platforms//os:windows"],
)
B
}
stock() { # NAME MODE(release|debug)
  cd "$S/$1"; local t=$SECONDS d
  last 6 "$FL" build windows "--$2"; echo "$1: flutter build windows --$2: $((SECONDS - t)) s"
  d="$S/$1/build/windows/x64/runner/$( [ "$2" = release ] && echo Release || echo Debug )"
  rm -rf "$O/$1-stock-$2"; cp -r "$d" "$O/$1-stock-$2"; ls -la "$O/$1-stock-$2"
}
bz() { # NAME MODE(opt|dbg|fastbuild) [OUTBASE]
  cd "$E2/$1"; local t=$SECONDS ob="${3:-C:/o/$1}"
  last 8 bazel "--output_base=$ob" build -c "$2" //:app; echo "$1: bazel build -c $2 //:app: $((SECONDS - t)) s"
  local d; d=$(bazel "--output_base=$ob" cquery -c "$2" --output=files //:app 2> /dev/null | tr -d '\r' | head -1); echo "bundle: $d"
  local dst="$O/$1-bazel-$2${3:+-2}"; rm -rf "$dst"; mkdir -p "$dst"; cp -r "$d/." "$dst/"; ls -la "$dst"
}
cmp_side() { # NAME A B: tree + PE of the exe and every DLL present in both
  local a="$O/$2" b="$O/$3"
  $PY "$L/wincmp.py" tree "$2=$a" "$3=$b" | tee "$O/cmp-$2-$3.md"
  $PY "$L/wincmp.py" pe "$2=$a/$1.exe" "$3=$b/$1.exe" | tee -a "$O/cmp-$2-$3.md"
  local f; for f in $(cd "$a" && ls *.dll 2> /dev/null); do
    [ -e "$b/$f" ] || continue; cmp -s "$a/$f" "$b/$f" && { echo "$f: same bytes"; continue; }
    $PY "$L/wincmp.py" pe "$2=$a/$f" "$3=$b/$f" | tee -a "$O/cmp-$2-$3.md"
  done
  for f in $(cd "$b" && ls *.dll 2> /dev/null); do [ -e "$a/$f" ] || $PY "$L/wincmp.py" pe "$3=$b/$f" | grep -i 'file size\|imports\|subsystem\|resources\|version info\|debug dir' || true; done
  find "$a/data" "$b/data" -type f -exec ls -la {} + | sed "s|$O/||" | sort -k9 || true
}
startup() { # NAME A B ROUNDS
  mkdir -p "$O/run"; $PY "$L/wincmp.py" run "$2=$O/$2/$1.exe" "$3=$O/$3/$1.exe" --rounds "$4" --out "$O/run" | tee -a "$O/run/$1.txt"
}
late() { [ $((SECONDS - START)) -lt 1800 ] || { echo "skipped: $((SECONDS - START)) s into the job"; exit 1; }; }

t_stock_rel() { stock ptmpl release; }
t_bz_opt() { bz ptmpl opt; }
t_cmp_rel() { cmp_side ptmpl ptmpl-bazel-opt ptmpl-stock-release; startup ptmpl ptmpl-bazel-opt ptmpl-stock-release 3; }
p_stock_rel() { stock pplug release; }
p_bz_opt() { bz pplug opt; }
p_cmp_rel() { cmp_side pplug pplug-bazel-opt pplug-stock-release; startup pplug pplug-bazel-opt pplug-stock-release 2; }
t_stock_dbg() { late; stock ptmpl debug; }
t_bz_dbg() { late; bz ptmpl dbg; }
t_cmp_dbg() { cmp_side ptmpl ptmpl-bazel-dbg ptmpl-stock-debug; startup ptmpl ptmpl-bazel-dbg ptmpl-stock-debug 2; }
t_bz_fast() { late; bz ptmpl fastbuild; $PY "$L/wincmp.py" pe "fastbuild=$O/ptmpl-bazel-fastbuild/ptmpl.exe" "opt=$O/ptmpl-bazel-opt/ptmpl.exe" "dbg=$O/ptmpl-bazel-dbg/ptmpl.exe"; }
t_repro() { late; bz ptmpl opt C:/o/r2; $PY "$L/wincmp.py" tree "first=$O/ptmpl-bazel-opt" "second=$O/ptmpl-bazel-opt-2"; }

smoke check
section setup setup
section t_stock_rel t_stock_rel setup
section t_bz_opt t_bz_opt setup
section t_cmp_rel t_cmp_rel t_stock_rel t_bz_opt
section p_stock_rel p_stock_rel setup
section p_bz_opt p_bz_opt setup
section p_cmp_rel p_cmp_rel p_stock_rel p_bz_opt
section t_stock_dbg t_stock_dbg setup
section t_bz_dbg t_bz_dbg setup
section t_cmp_dbg t_cmp_dbg t_stock_dbg t_bz_dbg
section t_bz_fast t_bz_fast t_bz_dbg t_bz_opt
section t_repro t_repro t_bz_opt
finish
