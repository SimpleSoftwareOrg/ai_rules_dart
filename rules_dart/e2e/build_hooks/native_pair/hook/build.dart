// Builds libpair_a and libnative_pair, which links libpair_a. On macOS
// libpair_a names itself `@loader_path/libpair_a.dylib`, so libnative_pair
// finds it beside itself wherever the two are bundled.
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final logger = Logger('')..onRecord.listen((r) => print(r.message));
    final bool macOS = input.config.code.targetOS == OS.macOS;
    await CBuilder.library(
      name: 'pair_a',
      assetName: 'pair_a.dart',
      sources: ['src/pair_a.c'],
      flags: [if (macOS) '-Wl,-install_name,@loader_path/libpair_a.dylib'],
    ).run(input: input, output: output, logger: logger);
    await CBuilder.library(
      name: 'native_pair',
      assetName: 'native_pair.dart',
      sources: ['src/pair_b.c'],
      libraries: ['pair_a'],
    ).run(input: input, output: output, logger: logger);
  });
}
