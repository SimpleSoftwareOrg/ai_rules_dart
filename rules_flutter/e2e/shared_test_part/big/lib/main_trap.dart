// Reached into the shared part via `a20.dart`: if a join ever placed the part
// before the test's own kernel, the VM would execute this `main()`.
void main() {
  throw StateError('part main() executed instead of test main()');
}

int trapTag() => 7;
