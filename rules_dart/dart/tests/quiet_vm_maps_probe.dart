// Prints whether this VM maps the experimental VM service isolate's snapshot.
// No package imports: a bare `dartvm` runs it from source.
import 'dart:io';

/// Whether the service isolate's snapshot is among this process's mappings.
bool mapsServiceSnapshot() =>
    File('/proc/self/maps')
        .readAsStringSync()
        .contains('dart_runtime_service_vm');

void main() => stdout.writeln('service_isolate=${mapsServiceSnapshot()}');
