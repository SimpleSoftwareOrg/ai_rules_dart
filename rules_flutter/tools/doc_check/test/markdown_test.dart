/// Unit tests for `rules_flutter` Markdown API reference rendering.
library;

import 'package:test/test.dart';

import '../markdown.dart';
import '../stardoc.dart';

void main() {
  test(
    'renders kwargs attrs, canonical re-export links, flags, and android_model',
    () {
      const defsMod = ModuleDoc(
        file: '//flutter:defs.bzl',
        doc: 'Core Flutter rules.',
        functions: [
          FuncDoc(
            name: 'my_app',
            doc: 'Builds an app. See attributes below.',
            file: '//flutter:defs.bzl',
            params: [
              ParamDoc(name: 'name', doc: 'Target name.', mandatory: true),
              ParamDoc(
                name: 'kwargs',
                doc: 'Forwarded attributes.',
                role: 5,
              ),
            ],
          ),
          FuncDoc(
            name: 'shared_fn',
            doc: 'Shared helper function.',
            file: '//flutter:defs.bzl',
            params: [
              ParamDoc(
                name: 'target',
                doc: 'Target label.',
                mandatory: true,
              ),
            ],
          ),
        ],
      );
      const linuxMod = ModuleDoc(
        file: '//flutter:linux.bzl',
        doc: 'Linux Flutter rules.',
        functions: [
          FuncDoc(
            name: 'shared_fn',
            doc: 'Shared helper function.',
            file: '//flutter:defs.bzl',
            params: [
              ParamDoc(
                name: 'target',
                doc: 'Target label.',
                mandatory: true,
              ),
            ],
          ),
        ],
      );
      const privMod = ModuleDoc(
        file: '//flutter/private:my_app.bzl',
        doc: 'Private impl.',
        callables: [
          CallableDoc(
            kind: 'rule',
            name: 'my_app',
            doc: 'Internal rule.',
            attrs: [
              AttrDoc(
                name: 'name',
                type: 1,
                nativelyDefined: true,
                mandatory: true,
              ),
              AttrDoc(
                name: 'srcs',
                type: 7,
                doc: 'Source files.',
                defaultValue: '[]',
              ),
            ],
          ),
        ],
      );
      const androidTargetsMod = ModuleDoc(
        file: '//flutter/private/android_model:targets.bzl',
        doc: 'Android model targets.',
        functions: [
          FuncDoc(
            name: 'android_model_app',
            doc: 'The Android app of a pinned Gradle model.',
            params: [
              ParamDoc(name: 'name', doc: 'Target name.', mandatory: true),
              ParamDoc(name: 'model', doc: 'Hub model.', mandatory: true),
              ParamDoc(name: 'info', doc: 'Hub info.', mandatory: true),
              ParamDoc(name: 'hub', doc: 'Hub prefix.', mandatory: true),
              ParamDoc(
                name: 'variant',
                doc: 'App variant.',
                defaultValue: '"debug"',
              ),
            ],
          ),
        ],
      );

      final Map<String, String> docs = renderApiDocs(
        [defsMod, linuxMod, privMod, androidTargetsMod],
        repo: 'rules_flutter',
        apiText:
            'flag @rules_flutter//flutter:profile bool_flag default=False\n',
        forwardedRules: const {
          '//flutter:defs.bzl#my_app': [
            ForwardedRuleSpec(
              fileLabel: '//flutter/private:my_app.bzl',
              symbolName: 'my_app',
            ),
          ],
        },
      );

      expect(
        docs.keys,
        unorderedEquals([
          'README.md',
          'android_model.md',
          'defs.md',
          'linux.md',
        ]),
      );
      expect(
        docs['defs.md'],
        contains('Forwards keyword arguments to `my_app`.'),
      );
      expect(
        docs['defs.md'],
        contains('| `srcs` | `LABEL_LIST` | No | `[]` | Source files. |'),
      );
      expect(
        docs['linux.md'],
        contains(
          'Re-exported from [`@rules_flutter//flutter:defs.bzl`](defs.md#shared_fn).',
        ),
      );
      expect(docs['linux.md'], isNot(contains('### Parameters')));
      expect(docs['android_model.md'], contains('## `flutter_android_app`'));
      expect(
        docs['android_model.md'],
        contains('| `variant` | `STRING` | No | `"debug"` | App variant. |'),
      );
      expect(docs['android_model.md'], isNot(contains('| `model` |')));
      expect(docs['README.md'], contains('@rules_flutter//flutter:pub'));
      expect(docs['README.md'], contains('@rules_flutter//tools/flutter_dev'));
      expect(docs['README.md'], contains('@rules_flutter//flutter:profile'));
    },
  );

  test('flags undocumented attributes on public rules', () {
    const badMod = ModuleDoc(
      file: '//flutter:defs.bzl',
      callables: [
        CallableDoc(
          kind: 'rule',
          name: 'bad_rule',
          attrs: [AttrDoc(name: 'missing')],
        ),
      ],
    );
    expect(
      findMissingAttributeDocs([badMod], forwardedRules: const {}),
      ['//flutter:defs.bzl:bad_rule.missing: missing attribute doc'],
    );
  });
}
