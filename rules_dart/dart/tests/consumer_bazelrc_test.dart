// Validates the shipped consumer bazelrc presets (`consumer.bazelrc`,
// `consumer_big_module.bazelrc`, `consumer_low_ram.bazelrc`) so pool caps,
// worker budgets, and safety invariants stay consistent.
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// Flags that weaken a gate, the lockfile, sandboxing, or output checking.
const List<String> _forbidden = [
  'lockfile_mode',
  'spawn_strategy',
  'strategy',
  'sandbox',
  'ignore_',
  'check_visibility',
  'noexperimental_check_',
];

List<String> _activeLines(String raw) => [
  for (final String line in raw.split('\n'))
    if (line.trim().isNotEmpty && !line.trim().startsWith('#')) line.trim(),
];

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final String consumerRaw = File(runfiles.rlocation(args[0]))
      .readAsStringSync();
  final String bigRaw = File(runfiles.rlocation(args[1])).readAsStringSync();
  final String lowRamRaw = File(runfiles.rlocation(args[2])).readAsStringSync();

  final Map<String, List<String>> presets = {
    'consumer.bazelrc': _activeLines(consumerRaw),
    'consumer_big_module.bazelrc': _activeLines(bigRaw),
    'consumer_low_ram.bazelrc': _activeLines(lowRamRaw),
  };

  test('no preset weakens gates, lockfiles, or sandboxing', () {
    for (final MapEntry<String, List<String>> entry in presets.entries) {
      expect(entry.value, isNotEmpty, reason: entry.key);
      for (final String line in entry.value) {
        final List<String> words = line.split(RegExp(r'\s+'));
        expect(words.length, 2, reason: '${entry.key}: $line');
        expect(
          words[0],
          anyOf('common', 'build', 'test', 'startup'),
          reason: '${entry.key}: $line',
        );
        for (final String bad in _forbidden) {
          expect(words[1], isNot(contains(bad)), reason: '${entry.key}: $line');
        }
      }
    }
  });

  test('no preset turns on fine-grained analysis dependencies (#1718)', () {
    for (final MapEntry<String, List<String>> entry in presets.entries) {
      expect(
        entry.value.where((String l) => l.contains('fine-dependencies')),
        isEmpty,
        reason: '${entry.key}: a warm worker can report outdated findings',
      );
    }
  });

  test('consumer.bazelrc caps heavy worker pools', () {
    final List<String> lines = presets['consumer.bazelrc']!;
    expect(
      lines,
      containsAll([
        'common --nobuild_runfile_links',
        'common --incompatible_exclude_starlark_flags_from_exec_config',
        'common --worker_max_instances=DartKernel=2',
        'common --worker_max_instances=DartAnalyzeBig=1',
        'common --worker_max_instances=DartAnalyzerSummaryBig=1',
        'common --worker_max_instances=DartKernelBig=1',
        'common --worker_max_instances=DartKernelLink=1',
        'common --worker_extra_flag=DartKernelLink=--max-cache-mb=512',
        'common --worker_max_instances=DartFormat=4',
        'common --worker_max_instances=DartBuildRunner=1',
        'common --worker_max_instances=DartAnalyze=4',
      ]),
    );
    expect(
      lines.where((String l) => l.contains('DartAnalyzerSummary=')),
      isEmpty,
    );
    expect(
      lines.where((String l) => l.contains('analyzer_fix_outputs')),
      isEmpty,
    );
  });

  test('consumer.bazelrc frees server memory, sets no -Xmx heap cap or GC', () {
    final List<String> lines = presets['consumer.bazelrc']!;
    expect(
      lines.where((String l) => l.startsWith('startup ')),
      unorderedEquals([
        'startup --host_jvm_args=-XX:G1PeriodicGCInterval=15000',
        'startup --host_jvm_args=-XX:MaxRAMPercentage=75',
        'startup --host_jvm_args=-XX:TrimNativeHeapInterval=30000',
      ]),
      reason: 'the heap free-ratio pair is in consumer_low_ram.bazelrc only',
    );
    expect(lines.where((String l) => l.contains('-Xmx')), isEmpty);
    expect(
      lines.where((String l) => l.contains(RegExp(r'-XX:\+Use\w+GC'))),
      isEmpty,
    );
  });

  test('consumer_big_module.bazelrc tunes bounded big-pool budgets', () {
    final List<String> lines = presets['consumer_big_module.bazelrc']!;
    expect(
      lines,
      containsAll([
        'common --worker_max_instances=DartKernelBig=1',
        'common --worker_extra_flag=DartKernelBig=--max-rss-mb=2560',
        'common --worker_extra_flag=DartKernelBig=--module-budget-mb=1280',
        'common --worker_extra_flag=DartKernelBig=--module-kb-per-source=85',
        'common --worker_max_instances=DartAnalyzeBig=1',
        'common --worker_max_instances=DartAnalyzerSummaryBig=1',
        'common --worker_extra_flag=DartAnalyzeBig=--analysis-cache-mb=1024',
        'common --worker_extra_flag=DartAnalyzerSummaryBig=--analysis-cache-mb=512',
        'common --worker_extra_flag=DartAnalyzeBig=--analysis-session-files=40000',
        'common --worker_extra_flag=DartAnalyzerSummaryBig=--analysis-session-files=40000',
        'common --worker_extra_flag=DartAnalyzeBig=--analysis-cache-dir=rules_dart_analysis_cache',
      ]),
    );
    expect(lines.where((String l) => l.contains('shared_test_part')), isEmpty);
  });

  test('consumer_low_ram.bazelrc caps JVM, total worker memory, and pools', () {
    final List<String> lines = presets['consumer_low_ram.bazelrc']!;
    expect(
      lines,
      containsAll([
        'startup --host_jvm_args=-Xmx1536m',
        'startup --host_jvm_args=-XX:MaxHeapFreeRatio=20',
        'startup --host_jvm_args=-XX:MinHeapFreeRatio=5',
        'common --features=low_memory_tests',
        'common --experimental_total_worker_memory_limit_mb=3072',
        'common --experimental_shrink_worker_pool',
        'common --experimental_worker_metrics_poll_interval=2s',
        'common --worker_max_instances=DartAnalyze=2',
        'common --worker_max_instances=DartAnalyzeBig=1',
        'common --worker_max_instances=DartAnalyzerSummaryBig=1',
        'common --worker_max_instances=DartKernel=1',
        'common --worker_max_instances=DartKernelBig=1',
        'common --worker_max_instances=DartKernelLink=1',
        'common --worker_max_instances=DartFormat=1',
        'common --worker_max_instances=DartBuildRunner=1',
        'common --worker_extra_flag=DartKernel=--max-rss-mb=1536',
        'common --worker_extra_flag=DartKernel=--keep-edited-min-sources=0',
        'common --worker_extra_flag=DartKernelBig=--max-rss-mb=1536',
        'common --worker_extra_flag=DartKernelBig=--module-budget-mb=768',
        'common --worker_extra_flag=DartKernelLink=--max-cache-mb=384',
        'common --worker_extra_flag=DartAnalyze=--analysis-cache-mb=0',
        'common --worker_extra_flag=DartAnalyzeBig=--analysis-cache-mb=512',
        'common --worker_extra_flag=DartAnalyzerSummaryBig=--analysis-cache-mb=384',
      ]),
    );
    expect(
      lines.where((String l) => l.contains('DartAnalyzerSummary=')),
      isEmpty,
    );
    expect(
      lines.where((String l) => l.contains(RegExp(r'-XX:\+Use\w+GC'))),
      isEmpty,
    );
    expect(
      lines.where(
        (String l) => l.contains('--worker_max_instances=DartAnalyze='),
      ),
      ['common --worker_max_instances=DartAnalyze=2'],
    );
    expect(lines.where((String l) => l.contains('extra_flag=DartAnalyze=')), [
      'common --worker_extra_flag=DartAnalyze=--analysis-cache-mb=0',
    ]);
    expect(
      lines.where((String l) => l.contains('TrimNativeHeapInterval')),
      isEmpty,
      reason: 'imported after consumer.bazelrc, it keeps its native trim',
    );
  });
}
