#!/bin/bash
# app.sh APP ERA DIR: DIR/git, DIR/ws (the packages of the era's last commit) and DIR/extra of a public app; FLUTTER is the SDK. Prints the options of `replay`.
# Needs git, curl and the network. Nothing of the app is kept anywhere else.
set -e; a=$1 e=$2 d=$3; mkdir -p $d; cd $d; D="$FLUTTER/bin/cache/dart-sdk/bin/dart"; export FLUTTER_ROOT=$FLUTTER CI=true
case $a in
zulip) u=https://github.com/zulip/zulip-flutter f= o=; case $e in 1) t=e5d485e6^;; 2) t=99b0a4b8^;; 3) t=959218f7^;; 4) t=71524fc1^;; esac ;;
ninja) u=https://github.com/invoiceninja/admin-portal f= o= t=c97ad0a2a50bdad753b647bc926e2cc75182564c ;;
neon) u=https://github.com/nextcloud/neon f= o="--app=example"; case $e in 1) t=3d7512f4;; 2) t=07aa3cea^;; esac ;;
news) u=https://github.com/VGVentures/news_toolkit f=flutter_news_example/ o="--folder=$f --entry=main/main_development.dart" t=6655bbc5 ;;
esac
[ -d git ] || git clone -q --no-checkout $u git; t=$(git -C git rev-parse $t)
if [ ! -f ws/.dart_tool/package_config.json ]; then
  rm -rf ws extra; mkdir ws extra; git -C git archive $t:$f | tar x -C ws; cd ws
  # neon: without what only its tests and lints need, with the published dynamic_color in place of a commit that is gone, and the icons that compile with this Flutter.
  [ $a != neon ] || python3 -I - <<'P'
import glob, re
for p in glob.glob('**/pubspec.yaml', recursive=True):
    t = open(p).read(); t = re.sub(r'(?m)^dev_dependencies:\n(?:[ \t]+.*\n?|\n)*', '', t); t = re.sub(r'(?m)^  - packages/neon_lints.*\n', '', t)
    t = re.sub(r'(flutter_material_design_icons: )\S+', r'\1^3.0.0+7447', t)
    open(p, 'w').write(re.sub(r'(?m)^  dynamic_color:\n(?:    .*\n?)+', '  dynamic_color: ^1.7.0\n', t))
P
  sed -i -E "s/^  sdk: '>=3\.1[3-9][^<]*</  sdk: '>=3.12.0 </; s/^  flutter: .*>=3\.[45][0-9].*/  flutter: '>=3.40.0'/" pubspec.yaml
  $D pub get --no-example > ../pub.log 2>&1 || { tail -20 ../pub.log; exit 1; }; cd ..
  C=$(python3 -I - <<'P'
import json
for p in json.load(open('ws/.dart_tool/package_config.json'))['packages']:
    if p['rootUri'].startswith('file:'): print(p['name'], p['rootUri'][7:])
P
)
  at() { echo "$C" | awk -v n=$1 '$1 == n {print $2}'; }
  if [ $a = ninja ]; then
    mkdir -p extra/invoiceninja_flutter/lib extra/material_design_icons_flutter/lib
    cp ws/lib/.env.dart.example extra/invoiceninja_flutter/lib/.env.dart
    sed -e "s/_MdiIconData(\(0x[0-9a-f]*\))/IconData(\1, fontFamily: 'Material Design Icons', fontPackage: 'material_design_icons_flutter')/" -e '/^class _MdiIconData/,$d' $(at material_design_icons_flutter)/lib/icon_map.dart > extra/material_design_icons_flutter/lib/icon_map.dart
    x=super_editor/lib/src/default_editor/document_ime/document_ime_communication.dart; mkdir -p extra/$(dirname $x)
    sed 's/^class DocumentImeInputClient extends .*{$/&\n  @override\n  void updateStyle(TextInputStyle style) {}\n/' $(at super_editor)/${x#super_editor/} > extra/$x
  fi
  if [ $a = news ]; then
    (cd ws && $D $FLUTTER/bin/cache/flutter_tools.snapshot gen-l10n >> ../pub.log 2>&1) || { tail -20 pub.log; exit 1; }
    mkdir -p extra/flutter_news_example/lib/l10n/arb; cp ws/lib/l10n/arb/*.dart extra/flutter_news_example/lib/l10n/arb/
  fi
fi
echo "--repository=$PWD/git --config=$PWD/ws/.dart_tool/package_config.json --extra=$PWD/extra --to=$t $o"
