import 'package:test/test.dart';
import 'package:ws_a/a.dart';

void main() {
  test('pub workspace member a resolves member b', () {
    expect(readWs(), 'a->from-ws-b');
  });
}
