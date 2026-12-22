import 'dart:convert';
import 'dart:io';

/// Fails an assertion when run with `--assert-fail`, unless assertions are off,
/// prints the VM options it was started with, and prints every argument it
/// received so forwarding can be checked.
void main(List<String> args) {
  if (args.contains('--assert-fail')) {
    assert(false, 'vm_options_assert_fired');
  }
  stdout.writeln('vm_options=${jsonEncode(Platform.executableArguments)}');
  stdout.writeln('resolved_executable=${Platform.resolvedExecutable}');
  stdout.writeln('args=${args.map((arg) => '[$arg]').join(',')}');
}
