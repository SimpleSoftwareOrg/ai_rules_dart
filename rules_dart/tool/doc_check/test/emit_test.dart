/// `--emit-rule-kinds`, `--emit-api` and `--emit-api-text` over a fixture.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:doc_check/checker.dart';
import 'package:doc_check/emit.dart';
import 'package:doc_check/stardoc_model.dart';
import 'package:test/test.dart';

import 'support/proto_builder.dart';

final Uint8List _module = module('//pkg:defs.bzl', 'Fixture module.', [
  rule(
    'fixture_lib',
    doc: 'Compiles a library.',
    attrs: [
      attribute(3, 'srcs', doc: 'Sources.', defaultValue: '[]'),
      attribute(3, 'name', native: true, mandatory: true),
    ],
  ),
  rule('fixture_test', doc: 'Runs a test.', test: true),
  rule('fixture_bin', doc: 'Runs a binary.', executable: true),
  rule('_private_rule', doc: 'Hidden rule.'),
  named(9, 'fixture_macro', doc: 'A macro.'),
  provider(
    'FixtureInfo',
    doc: 'Facts.',
    fields: {'srcs': 'Sources.', 'deps': 'Deps.'},
  ),
  function(
    'fixture_fn',
    doc: 'Does work.',
    params: [
      param('target'),
      param('mode', defaultValue: '"fast"'),
      param('args', role: 4),
      param('kwargs', role: 5),
    ],
  ),
  extension('fixture_ext', doc: 'Ext.', tags: [('tag', 'A tag.')]),
]);

const _expAttr =
    '@rules_x//pkg:more.bzl exp_rule attr mode STRING default="x" '
    '[experimental]';
const _deprecatedAttr =
    '@rules_x//pkg:more.bzl kept_rule attr old STRING '
    'default={ "a": 1, } [deprecated]';

Object? _json(String text) => jsonDecode(text);

Map<String, Object?> _map(Object? value) => value! as Map<String, Object?>;

void main() {
  final List<ModuleDoc> modules = decodeExtracts([_module]);

  test('--emit-rule-kinds lists the kind of each public symbol per file', () {
    expect(_json(emitRuleKinds(modules)), {
      '//pkg:defs.bzl': {
        'fixture_lib': 'rule',
        'fixture_test': 'test',
        'fixture_bin': 'executable',
        'fixture_macro': 'macro',
        'fixture_ext': 'module_extension',
      },
    });
  });

  test('--emit-api lists attributes with natively_defined', () {
    final Map<String, Object?> api = _map(_json(emitApi(modules)));
    final Map<String, Object?> lib = _map(
      _map(api['//pkg:defs.bzl'])['fixture_lib'],
    );
    expect(lib['kind'], 'rule');
    expect(lib['attributes'], [
      {
        'name': 'srcs',
        'type': 'STRING',
        'mandatory': false,
        'default': '[]',
        'natively_defined': false,
      },
      {
        'name': 'name',
        'type': 'STRING',
        'mandatory': true,
        'default': '',
        'natively_defined': true,
      },
    ]);
  });

  test('--emit-api lists provider fields and parameters with kinds', () {
    final Map<String, Object?> api = _map(_json(emitApi(modules)));
    final Map<String, Object?> file = _map(api['//pkg:defs.bzl']);
    expect(file['FixtureInfo'], {
      'kind': 'provider',
      'fields': ['srcs', 'deps'],
    });
    expect(_map(file['fixture_fn'])['parameters'], [
      {'name': 'target', 'kind': 'ordinary', 'mandatory': true, 'default': ''},
      {
        'name': 'mode',
        'kind': 'ordinary',
        'mandatory': false,
        'default': '"fast"',
      },
      {'name': 'args', 'kind': 'varargs', 'mandatory': true, 'default': ''},
      {'name': 'kwargs', 'kind': 'kwargs', 'mandatory': true, 'default': ''},
    ]);
    expect(_map(file['fixture_ext'])['tag_classes'], {'tag': <Object>[]});
    expect(file.containsKey('_private_rule'), isFalse);
  });

  test('--emit-api-text writes one sorted line per item, without doc text', () {
    final List<ModuleDoc> marked = decodeExtracts([
      module('//pkg:more.bzl', 'More.', [
        rule(
          'exp_rule',
          doc: 'Experimental. May change.',
          attrs: [
            attribute(3, 'name', type: 1, mandatory: true),
            attribute(3, 'mode', doc: 'Fast or slow.', defaultValue: '"x"'),
          ],
        ),
        rule(
          'kept_rule',
          doc: 'Stable.',
          attrs: [
            attribute(
              3,
              'old',
              doc: 'Deprecated. Use `new`.',
              defaultValue: '{\n    "a": 1,\n}',
            ),
          ],
        ),
        provider(
          'MoreInfo',
          doc: 'More.',
          fields: {'files': 'depset[File]: Beta. The files.'},
        ),
      ]),
    ]);
    expect(emitApiText([...modules, ...marked], repo: 'rules_x').split('\n'), [
      '@rules_x//pkg:defs.bzl FixtureInfo field deps',
      '@rules_x//pkg:defs.bzl FixtureInfo field srcs',
      '@rules_x//pkg:defs.bzl FixtureInfo provider',
      '@rules_x//pkg:defs.bzl fixture_bin rule',
      '@rules_x//pkg:defs.bzl fixture_ext module_extension',
      '@rules_x//pkg:defs.bzl fixture_ext tag tag',
      '@rules_x//pkg:defs.bzl fixture_fn function',
      '@rules_x//pkg:defs.bzl fixture_fn param **kwargs',
      '@rules_x//pkg:defs.bzl fixture_fn param *args',
      '@rules_x//pkg:defs.bzl fixture_fn param mode default="fast"',
      '@rules_x//pkg:defs.bzl fixture_fn param target mandatory',
      '@rules_x//pkg:defs.bzl fixture_lib attr srcs STRING default=[]',
      '@rules_x//pkg:defs.bzl fixture_lib rule',
      '@rules_x//pkg:defs.bzl fixture_macro macro',
      '@rules_x//pkg:defs.bzl fixture_test rule',
      '@rules_x//pkg:more.bzl MoreInfo field files [beta]',
      '@rules_x//pkg:more.bzl MoreInfo provider',
      _expAttr,
      '@rules_x//pkg:more.bzl exp_rule rule [experimental]',
      _deprecatedAttr,
      '@rules_x//pkg:more.bzl kept_rule rule',
      '',
    ]);
  });

  test('a changed doc text leaves the API lines alone', () {
    List<String> lines(String doc) => emitApiText(
      decodeExtracts([
        module('//pkg:a.bzl', 'A.', [
          rule(
            'r',
            doc: doc,
            attrs: [attribute(3, 'a', doc: doc)],
          ),
        ]),
      ]),
      repo: 'rules_x',
    ).split('\n');
    expect(lines('Builds it.'), lines('Builds it, faster.'));
  });

  test('apiTextDiff names the lines each side lacks, ignoring other lines', () {
    const file =
        '# header\n@x a rule\n@x a attr old STRING default=[]\n'
        'flag @x//:f bool_flag default=False\n';
    const generated = '@x a rule\n@x a attr new STRING default=[]\n';
    final ({List<String> added, List<String> removed}) diff = apiTextDiff(
      file,
      generated,
    );
    expect(diff.removed, ['@x a attr old STRING default=[]']);
    expect(diff.added, ['@x a attr new STRING default=[]']);
  });

  test('--emit-api-text leaves out files in private and internal folders', () {
    final List<ModuleDoc> private = decodeExtracts([
      module('//pkg/private:impl.bzl', 'Impl.', [rule('impl_rule')]),
      module('//pkg/internal/x:impl.bzl', 'Impl.', [rule('inner_rule')]),
      module('//pkg/privately:ok.bzl', 'Ok.', [rule('ok_rule')]),
    ]);
    expect(
      emitApiText(private, repo: 'rules_x'),
      ['@rules_x//pkg/privately:ok.bzl ok_rule rule', ''].join('\n'),
    );
  });

  test('apiTextDiff leaves kwarg lines to public_api_test.py', () {
    const file = '@x m function\n@x m kwarg srcs LABEL_LIST default=(none)\n';
    final ({List<String> added, List<String> removed}) diff = apiTextDiff(
      file,
      '@x m function\n',
    );
    expect(diff.removed, isEmpty);
    expect(diff.added, isEmpty);
  });
}
