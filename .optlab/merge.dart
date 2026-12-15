// merge.dart IN_DIR OUT_DIR PLATFORM_DILL: every IN_DIR/*.dill (a test kernel the rules link: concatenated components) read into one
// Component and written as ONE component to OUT_DIR, with the VM's call-site attributes kept. Lab tool, run with the
// rules' own module-compiler sources (package:kernel and package:vm of the same SDK) as its package config.
import 'dart:io';

import 'package:kernel/binary/ast_from_binary.dart';
import 'package:kernel/binary/ast_to_binary.dart';
import 'package:kernel/kernel.dart';
import 'package:vm/modular/metadata/call_site_attributes.dart';

Future<void> main(List<String> args) async {
  final platform = File(args[2]).readAsBytesSync();
  final files = Directory(args[0]).listSync().whereType<File>().where((f) => f.path.endsWith('.dill')).toList();
  for (final f in files) {
    final sw = Stopwatch()..start();
    final component = Component()..addMetadataRepository(CallSiteAttributesMetadataRepository());
    // The platform first, so the test kernel's references to dart: libraries bind; it is left out of the output again.
    BinaryBuilder(platform).readComponent(component);
    BinaryBuilder(f.readAsBytesSync()).readComponent(component);
    // The first component with a main sets it (later ones do not overwrite); fall back to the rules' bootstrap.
    if (component.mainMethod == null) {
      final entry = component.libraries.firstWhere((l) => l.importUri.toString().endsWith('_bootstrap.dart'));
      component.setMainMethodAndMode(entry.procedures.firstWhere((p) => p.name.text == 'main').reference, true);
    }
    final out = File('${args[1]}/${f.uri.pathSegments.last}');
    final sink = out.openWrite();
    BinaryPrinter(sink, libraryFilter: (l) => !l.importUri.isScheme('dart')).writeComponentFile(component);
    await sink.close();
    print('${f.uri.pathSegments.last}: ${component.libraries.where((l) => !l.importUri.isScheme('dart')).length} libraries, main ${component.mainMethod?.enclosingLibrary.importUri}, '
        '${out.lengthSync()} B, ${sw.elapsedMilliseconds} ms');
  }
}
