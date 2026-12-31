// The cache of kept modules: which module goes when another comes, what the
// budget bounds, and that a module never answers for another. And the requests
// that say which modules are being edited, and so worth keeping.

import 'package:test/test.dart';

import 'module_lru.dart';

void main() {
  const int mb = 1 << 20;

  test('keeps modules while their cost fits the budget', () {
    final lru = ModuleLru<String>(300 * mb);
    expect(lru.put('a', 'A', 100 * mb), isEmpty);
    expect(lru.put('b', 'B', 100 * mb), isEmpty);
    expect(lru.put('c', 'C', 100 * mb), isEmpty);
    expect(lru.keys, ['a', 'b', 'c']);
    expect(lru.totalBytes, 300 * mb);
  });

  test('drops the least recently used first, and only as many as needed', () {
    final lru = ModuleLru<String>(300 * mb);
    for (final id in ['a', 'b', 'c']) {
      lru.put(id, id.toUpperCase(), 100 * mb);
    }
    expect(lru.put('d', 'D', 100 * mb), ['a']);
    expect(lru.keys, ['b', 'c', 'd']);
    // A big module costs two small ones.
    expect(lru.put('e', 'E', 200 * mb), ['b', 'c']);
    expect(lru.keys, ['d', 'e']);
    expect(lru.totalBytes, 300 * mb);
  });

  test('taking a module and putting it back makes it the most recent', () {
    final lru = ModuleLru<String>(300 * mb);
    for (final id in ['a', 'b', 'c']) {
      lru.put(id, id.toUpperCase(), 100 * mb);
    }
    expect(lru.take('a')?.value, 'A');
    expect(lru.totalBytes, 200 * mb);
    expect(lru.put('a', 'A2', 100 * mb), isEmpty);
    expect(lru.keys, ['b', 'c', 'a']);
    expect(lru.put('d', 'D', 100 * mb), ['b']);
  });

  test('never drops the module it was given, however big', () {
    final lru = ModuleLru<String>(100 * mb);
    lru.put('a', 'A', 50 * mb);
    expect(lru.put('big', 'BIG', 900 * mb), ['a']);
    expect(lru.keys, ['big']);
    expect(lru.put('next', 'N', 10 * mb), ['big']);
    expect(lru.keys, ['next']);
  });

  test('a module answers for its own id only', () {
    final lru = ModuleLru<String>(1000 * mb);
    lru.put('a', 'A', mb);
    lru.put('b', 'B', mb);
    expect(lru['b'], 'B', reason: 'and looking at it takes nothing');
    expect(lru.take('b')?.value, 'B');
    expect(lru.take('b'), isNull);
    expect(lru['b'], isNull);
    expect(lru.take('c'), isNull);
    expect(lru.take('a')?.value, 'A');
    expect(lru.isEmpty, isTrue);
  });

  test('a budget of 0 keeps one module', () {
    final lru = ModuleLru<String>(0);
    expect(lru.put('a', 'A', mb), isEmpty);
    expect(lru.put('b', 'B', mb), ['a']);
    expect(lru.keys, ['b']);
  });

  test('replacing a module does not count it twice', () {
    final lru = ModuleLru<String>(250 * mb);
    lru.put('a', 'A', 100 * mb);
    lru.put('b', 'B', 100 * mb);
    expect(lru.put('a', 'A2', 120 * mb), isEmpty);
    expect(lru.totalBytes, 220 * mb);
    lru.remove('a');
    expect(lru.totalBytes, 100 * mb);
    expect(lru.length, 1);
  });

  group('a module is worth keeping', () {
    /// Sends requests for [ids] in turn, each under its key in [keys] (`k`
    /// unless given), as the worker does: a module worth keeping is kept, at
    /// 100 MB. Returns which were: `+` kept already, `*` from now on, `-` not.
    String serve(
      ModuleEdits edits,
      ModuleLru<String> kept,
      String ids, {
      Map<String, String> keys = const {},
      bool large = false,
    }) => [
      for (final String id in ids.split(''))
        () {
          final bool had = kept.contains(id);
          final bool worth = edits.request(
            id,
            keys[id] ?? 'k',
            100 * mb,
            kept,
            [],
            keepAtNewKey: () => large,
          );
          if (!worth) {
            kept.remove(id);
            return '-';
          }
          kept
            ..take(id)
            ..put(id, id, 100 * mb);
          edits.setCost(id, 100 * mb);
          return had ? '+' : '*';
        }(),
    ].join();

    test('from its second request with nothing but its sources changed', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(300 * mb);
      expect(serve(edits, kept, 'abcabc'), '---***');
      expect(serve(edits, kept, 'a', keys: {'a': 'other'}), '-');
      expect(kept.keys, ['b', 'c']);
      expect(serve(edits, kept, 'aaa'), '-*+');
    });

    test('once more at a new key, when it was edited and is large', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(300 * mb);
      String at(String key, String ids, {bool large = true}) =>
          serve(edits, kept, ids, keys: {'a': key}, large: large);
      expect(at('1', 'aa'), '-*');
      expect(at('2', 'a'), '+', reason: 'edited since its key was new');
      expect(at('3', 'a'), '-', reason: 'not edited since');
      expect(at('3', 'aa'), '*+');
      expect(at('4', 'aa'), '++', reason: 'and an edit counts again');
      expect(at('5', 'a'), '+');
      expect(at('5', 'a'), '+');
      expect(at('6', 'a', large: false), '-');
      // One the worker dropped has nothing left to keep.
      expect(at('6', 'a'), '*');
      kept.remove('a');
      edits.evicted('a');
      expect(at('7', 'a'), '-');
    });

    test('but not in place of one asked for since: edits that take turns '
        'between more modules than fit leave those that fit', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(300 * mb);
      expect(serve(edits, kept, 'abcde' * 4), '-----***--+++--+++--');
      // Two that take turns push out what nobody asks for any more.
      expect(serve(edits, kept, 'dede'), '**++');
    });

    test('and always when fewer than the least number are kept', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(50 * mb, atLeast: 2);
      expect(serve(edits, kept, 'abababcab'), '--**++-++');
      expect(serve(edits, kept, 'cc'), '-*');
      expect(kept.keys, ['b', 'c']);
      // One the worker had to drop has no such right.
      kept.remove('b');
      edits.evicted('b');
      expect(serve(edits, kept, 'bcbc'), '-+-+');
    });

    test('and one that turned out too big only when it is asked for again '
        'at once', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(300 * mb);
      expect(serve(edits, kept, 'abab'), '--**');
      kept.remove('a');
      edits.evicted('a');
      expect(serve(edits, kept, 'ab'), '-+');
      expect(serve(edits, kept, 'aa'), '-*');
      expect(kept.keys, ['a']);
    });

    test('evicts unedited modules before edited ones and does not let them '
        'block eviction', () {
      final edits = ModuleEdits();
      final kept = ModuleLru<String>(200 * mb);
      // `a` is edited and kept; `u` is unedited and more recent.
      expect(serve(edits, kept, 'aa'), '-*');
      kept.put('u', 'u', 100 * mb, unedited: true);
      expect(kept.isUnedited('u'), isTrue);
      expect(kept.evictionOrder, ['u', 'a']);
      // `b` is asked for twice while `u` is newer: `u` goes first, `a` stays.
      expect(edits.request('b', 'k', 100 * mb, kept, []), isFalse);
      edits.request('u', 'ku', 100 * mb, kept, []);
      final dropped = <String>[];
      expect(edits.request('b', 'k', 100 * mb, kept, dropped), isTrue);
      expect(dropped, ['u']);
      expect(kept.keys, ['a']);
      // Over-budget put also drops unedited modules before edited ones.
      kept.put('u2', 'u2', 100 * mb, unedited: true);
      expect(kept.put('c', 'c', 100 * mb), ['u2']);
      expect(kept.keys, ['a', 'c']);
      // Not even its own put lets an unedited module replace an edited one.
      expect(kept.put('u3', 'u3', 100 * mb, unedited: true), ['u3']);
      expect(kept.keys, ['a', 'c']);
    });

    test('from its first request when it arrives alone (fake clock)', () {
      var now = 0;
      const s = 1000000;
      const ms = 1000;
      final edits = ModuleEdits(clock: () => now);
      final kept = ModuleLru<String>(300 * mb);
      bool ask(
        String id, {
        String key = 'k',
        int take = 0,
        List<String>? dropped,
      }) {
        edits.beginRequest();
        final bool worth = edits.request(
          id,
          key,
          100 * mb,
          kept,
          dropped ?? [],
        );
        if (worth) {
          kept.put(id, id, 100 * mb, unedited: edits.keptAlone);
          edits.setCost(id, 100 * mb);
        }
        now += take;
        edits.endRequest();
        return worth;
      }

      // First request of the worker process arrives alone and is unconfirmed.
      expect(ask('a', take: 5 * s), isTrue);
      expect(edits.keptAlone, isTrue);
      expect(kept.isUnedited('a'), isTrue);
      // Immediate next request (even after a long compile) is not alone.
      now += 50 * ms;
      expect(ask('b'), isFalse);
      expect(edits.keptAlone, isFalse);
      // Idle gap just below threshold is not alone.
      now += 1999 * ms;
      expect(ask('c'), isFalse);
      // Small request (endRequest without request) resets idle clock.
      now += 3 * s;
      edits.beginRequest();
      edits.endRequest();
      now += 100 * ms;
      expect(ask('d'), isFalse);
      // Idle gap at threshold: replaces the single unconfirmed module `a`.
      now += 2 * s;
      final replaced = <String>[];
      expect(ask('e', dropped: replaced), isTrue);
      expect(edits.keptAlone, isTrue);
      expect(replaced, ['a']);
      expect(kept.keys, ['e']);
      expect(kept.isUnedited('e'), isTrue);
      // A second request with the same key confirms `e`.
      now += 50 * ms;
      expect(ask('e'), isTrue);
      expect(edits.keptAlone, isFalse);
      expect(kept.isUnedited('e'), isFalse);
      // An unconfirmed module whose key changes drops without keepAtNewKey.
      now += 3 * s;
      expect(ask('f'), isTrue);
      expect(kept.isUnedited('f'), isTrue);
      now += 50 * ms;
      expect(
        edits.request(
          'f',
          'other',
          100 * mb,
          kept,
          [],
          keepAtNewKey: () => true,
        ),
        isFalse,
      );
      // A module already seen with a different key is not kept when alone.
      now += 3 * s;
      expect(ask('b', key: 'other'), isFalse);
      expect(edits.keptAlone, isFalse);
    });

    test('an alone first request does not evict edited modules', () {
      var now = 0;
      const s = 1000000;
      final edits = ModuleEdits(clock: () => now);
      final kept = ModuleLru<String>(200 * mb, atLeast: 2);
      bool ask(String id) {
        edits.beginRequest();
        final dropped = <String>[];
        final bool worth = edits.request(id, 'k', 100 * mb, kept, dropped);
        expect(dropped, isEmpty);
        if (worth) {
          kept.put(id, id, 100 * mb);
          edits.setCost(id, 100 * mb);
        }
        edits.endRequest();
        return worth;
      }

      expect(ask('a'), isTrue);
      now += 3 * s;
      expect(ask('b'), isTrue);
      // Budget full with two edited modules: alone request `c` waits.
      now += 3 * s;
      expect(ask('c'), isFalse);
      expect(kept.keys, ['a', 'b']);
    });

    test('from its second edit in a row when onSecondEdit is set', () {
      var now = 0;
      const s = 1000000;
      const ms = 1000;
      final edits = ModuleEdits(clock: () => now);
      final kept = ModuleLru<String>(300 * mb);
      String ask(String id, {bool second = true}) {
        edits.beginRequest();
        final bool had = kept.contains(id);
        final bool worth = edits.request(
          id,
          'k',
          100 * mb,
          kept,
          [],
          onSecondEdit: second,
        );
        if (worth) {
          kept.put(id, id, 100 * mb, unedited: edits.keptAlone);
          edits.setCost(id, 100 * mb);
        }
        edits.endRequest();
        return !worth ? '-' : (had ? '+' : '*');
      }

      // First alone edit is remembered only; second in a row keeps confirmed.
      expect(ask('a'), '-');
      now += 3 * s;
      expect(ask('a'), '*');
      expect(edits.keptAlone, isFalse);
      expect(kept.isUnedited('a'), isFalse);
      now += 3 * s;
      expect(ask('a'), '+');

      // Taking turns between unkept modules keeps neither; two in a row keeps.
      now += 3 * s;
      expect(ask('b'), '-');
      now += 3 * s;
      expect(ask('c'), '-');
      now += 3 * s;
      expect(ask('b'), '-');
      now += 3 * s;
      expect(ask('b'), '*');

      // A batch compile clears the remembered module before the next edit.
      final batchEdits = ModuleEdits(clock: () => now);
      final batchKept = ModuleLru<String>(300 * mb);
      String batchAsk(String id) {
        batchEdits.beginRequest();
        final bool worth = batchEdits.request(
          id,
          'k',
          100 * mb,
          batchKept,
          [],
          onSecondEdit: true,
        );
        if (worth) batchKept.put(id, id, 100 * mb);
        batchEdits.endRequest();
        return worth ? '*' : '-';
      }

      expect(batchAsk('a'), '-');
      now += 10 * ms;
      expect(batchAsk('b'), '-');
      now += 3 * s;
      expect(batchAsk('b'), '-');
      now += 3 * s;
      expect(batchAsk('b'), '*');
    });
  });
}
