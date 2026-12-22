// One library with two fixable problems of different codes: a missing
// `@override` (`annotate_overrides`) and a `var` that can be `final`
// (`prefer_final_locals`). The `fix_codes` build setting selects one of them;
// the default applies both.
class Base {
  int value() => 1;
}

class Child extends Base {
  int value() {
    var local = 2;
    return local;
  }
}
