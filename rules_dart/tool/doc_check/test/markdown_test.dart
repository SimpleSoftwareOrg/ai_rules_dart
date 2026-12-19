/// Unit tests for Markdown API rendering, `**kwargs` forwarding, re-export
/// canonical links, missing-doc rejection, and index generation.
library;

import 'dart:typed_data';

import 'package:doc_check/checker.dart';
import 'package:doc_check/markdown.dart';
import 'package:doc_check/stardoc_model.dart';
import 'package:test/test.dart';

import 'support/proto_builder.dart';

void main() {
  test('renders index with runnable targets, flags, and canonical cross-links', () {
    final Uint8List defsProto = module('//dart:defs.bzl', 'Core rules.', [
      function(
        'widget_lib',
        doc: 'Builds a widget library. Also accepts common options.',
        params: [
          param('name', doc: 'Target name.'),
          param('kwargs', doc: 'Forwarded attributes.', role: 5),
        ],
      ),
      provider(
        'WidgetInfo',
        doc: 'Widget provider.',
        fields: {'out': 'Output.'},
      ),
    ]);
    final Uint8List providersProto = module(
      '//dart:providers.bzl',
      'Core providers.',
      [
        sub(2, [
          str(1, 'WidgetInfo'),
          str(2, 'Widget provider.'),
          sub(3, [str(1, 'out'), str(2, 'Output file.')]),
          sub(4, [str(1, 'WidgetInfo'), str(2, '//dart:providers.bzl')]),
        ]),
      ],
    );
    // Also attach origin on defsProto's re-export so //dart:providers.bzl wins.
    final Uint8List defsWithOriginProto = module(
      '//dart:defs.bzl',
      'Core rules.',
      [
        function(
          'widget_lib',
          doc: 'Builds a widget library. Also accepts common options.',
          params: [
            param('name', doc: 'Target name.'),
            param('kwargs', doc: 'Forwarded attributes.', role: 5),
          ],
        ),
        sub(2, [
          str(1, 'WidgetInfo'),
          str(2, 'Widget provider.'),
          sub(3, [str(1, 'out'), str(2, 'Output file.')]),
          sub(4, [str(1, 'WidgetInfo'), str(2, '//dart:providers.bzl')]),
        ]),
      ],
    );
    final Uint8List privProto = module(
      '//dart/private:widget_lib.bzl',
      'Impl.',
      [
        rule(
          'widget_lib',
          doc: 'Internal rule.',
          attrs: [
            attribute(3, 'name', type: 1, native: true, mandatory: true),
            attribute(
              3,
              'srcs',
              type: 7,
              doc: 'Source files.',
              defaultValue: '[]',
            ),
            attribute(
              3,
              'strict',
              type: 8,
              doc: 'Strict mode.',
              defaultValue: 'False',
            ),
          ],
        ),
      ],
    );

    final List<ModuleDoc> modules = decodeExtracts([
      defsWithOriginProto,
      providersProto,
      privProto,
    ]);
    expect(defsProto, isNotEmpty);
    final Map<String, String> docs = renderApiDocs(
      modules,
      repo: 'rules_dart',
      apiText: 'flag @rules_dart//dart:auto_binary_mode string_flag default="kernel"\n',
      forwardedRules: const {
        '//dart:defs.bzl#widget_lib': [
          ForwardedRuleSpec(
            fileLabel: '//dart/private:widget_lib.bzl',
            symbolName: 'widget_lib',
          ),
        ],
      },
    );

    expect(
      docs.keys,
      unorderedEquals(['README.md', 'defs.md', 'providers.md']),
    );
    final String defsMd = docs['defs.md']!;
    expect(defsMd, contains('Attributes forwarded via `**kwargs`'));
    expect(defsMd, contains('Forwards keyword arguments to `widget_lib`.'));
    expect(
      defsMd,
      contains('| `srcs` | `LABEL_LIST` | No | `[]` | Source files. |'),
    );
    expect(
      defsMd,
      contains('| `strict` | `BOOLEAN` | No | `False` | Strict mode. |'),
    );
    expect(
      defsMd,
      contains(
        'Re-exported from [`@rules_dart//dart:providers.bzl`](providers.md#widgetinfo).',
      ),
    );
    expect(defsMd, isNot(contains('| `out` |')));

    final String providersMd = docs['providers.md']!;
    expect(providersMd, contains('| `out` | Output file. |'));

    final String indexMd = docs['README.md']!;
    expect(indexMd, contains('@rules_dart//dart'));
    expect(indexMd, contains('@rules_dart//dart:auto_binary_mode'));
    expect(indexMd, contains('[`widget_lib`](defs.md#widget_lib)'));
    expect(indexMd, contains('Builds a widget library.'));
  });

  test('reports missing attribute doc text on public or forwarded rules', () {
    final Uint8List defsProto = module('//dart:defs.bzl', 'Core.', [
      rule(
        'broken_rule',
        doc: 'Broken rule.',
        attrs: [attribute(3, 'undocumented')],
      ),
    ]);
    final List<ModuleDoc> modules = decodeExtracts([defsProto]);
    final List<String> gaps = findMissingAttributeDocs(
      modules,
      forwardedRules: const {},
    );
    expect(gaps, [
      '//dart:defs.bzl:broken_rule.undocumented: missing attribute doc',
    ]);
  });

  test('detects public non-shim .bzl sources vs shims and private files', () {
    expect(
      isPublicBzlSource('dart/defs.bzl', 'visibility("public")\n'),
      isTrue,
    );
    expect(
      isPublicBzlSource(
        'dart/project.bzl',
        '# public-api: shim\nvisibility("public")\n',
      ),
      isFalse,
    );
    expect(
      isPublicBzlSource('dart/private/foo.bzl', 'visibility("public")\n'),
      isFalse,
    );
    expect(pageNameForLabel('//dart/pub/plan:defs.bzl'), 'pub_plan_defs.md');
  });
}
