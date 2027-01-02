// The messages and the traces of the errors a test can meet.
// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
// ignore_for_file: avoid_dynamic_calls
// ignore_for_file: avoid_catching_errors
// ignore_for_file: unnecessary_type_name_in_constructor
// ignore_for_file: omit_local_variable_types
// ignore_for_file: unnecessary_lambdas
@TestOn('browser')
library;

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

class Broken implements Exception {
  Broken(this.why);

  final String why;

  @override
  String toString() => 'Broken: $why';
}

class Late {
  late final int value;
}

void thrower() => throw Broken('here');

void main() {
  void report(String label, void Function() body) {
    try {
      body();
      show(label, 'no error');
    } on Object catch (e) {
      show(label, e);
    }
  }

  test('the errors of the core library', () {
    final list = <int>[1];
    report('range', () => list[int.parse('3')]);
    report('state', () => <int>[].first);
    report('format', () => int.parse('x'));
    report('argument', () => RangeError.checkValueInInterval(5, 0, 1));
    report('concurrent', () {
      for (final _ in list) {
        list.add(2);
      }
    });
    report('unmodifiable', () => const <int>[1].add(2));
    expect(() => <int>[].single, throwsStateError);
  });

  test('the errors of the language', () {
    final dynamic d = int.parse('1');
    report('no method', () => (d as dynamic).nope());
    report('dynamic type', () => show('never', d as String));
    final int? n = int.tryParse('x');
    report('null check', () => n!.isEven);
    report('late', () => Late().value);
    expect(() => d.nope(), throwsNoSuchMethodError);
  });

  test('an own exception keeps its words through rethrow', () {
    report('rethrow', () {
      try {
        thrower();
      } on Broken {
        rethrow;
      }
    });
    expect(thrower, throwsA(isA<Broken>()));
  });

  test('a stack trace names the function that threw', () {
    try {
      thrower();
    } on Broken catch (_, s) {
      show('names thrower', '$s'.contains('thrower'));
    }
    final here = StackTrace.current.toString();
    show('current is not empty', here.isNotEmpty);
    expect(here, isNotEmpty);
  });

  test('an Error carries its trace', () {
    try {
      throw StateError('kept');
    } on StateError catch (e) {
      show('has trace', e.stackTrace != null);
      expect(e.stackTrace, isNotNull);
    }
  });

  test('a failing matcher reads the same', () {
    try {
      expect({'a': 1}, {'a': 2}, reason: 'parity');
    } on TestFailure catch (e) {
      show('failure', e.message);
    }
  });
}
