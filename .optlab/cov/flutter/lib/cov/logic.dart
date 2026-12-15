/// Coverage parity fixture: plain lines, an ignored line, an ignored block, a
/// loop, a part file and a function no test calls.
library;

part 'logic_part.dart';

int classify(int n) {
  if (n < 0) {
    return -1;
  }
  if (n == 0) return 0; // coverage:ignore-line
  return 1;
}

// coverage:ignore-start
int ignoredBlock(int n) {
  final m = n * 2;
  return m + 1;
}
// coverage:ignore-end

int loop(int n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    s += i;
  }
  return s;
}

int neverCalled() {
  final x = 40;
  return x + 2;
}
