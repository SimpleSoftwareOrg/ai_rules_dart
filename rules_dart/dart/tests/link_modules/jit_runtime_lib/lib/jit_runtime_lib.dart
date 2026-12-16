/// Returns `dart.vm.product` evaluated inside the library's compiled module.
bool jitRuntimeLibProduct() =>
    // Reads the compile-time environment constant baked into the module.
    // ignore: do_not_use_environment
    const bool.fromEnvironment('dart.vm.product');

/// Returns the `RUNTIME_TAG` define evaluated inside the library's module.
String jitRuntimeLibTag() =>
    // Reads the binary define propagated to the library module.
    // ignore: do_not_use_environment
    const String.fromEnvironment('RUNTIME_TAG');
