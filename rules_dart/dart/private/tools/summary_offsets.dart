/// Name offsets for the declarations an analysis context reads from summary
/// bundles.
///
/// A summary has no offsets, so that an edit of a body or a comment in a
/// dependency changes no summary (see ai-docs/performance/decisions.md), and
/// the analyzer reads its declarations without any. Parts of the analyzer do
/// not expect that: it reports no subtype of a `base` or `final` class that
/// is not one itself, and throws when it explains why a property was not
/// promoted. Both want the offset only for a context message.
///
/// So each named declaration gets the same made-up offset, 0, when it is
/// read. No summary, action input or cache key holds it, and nothing may
/// print it: `analyzer_summary` prints no context messages, only a finding's
/// own message, which is about the file analyzed.
library;

import 'package:analyzer/file_system/file_system.dart' show ResourceProvider;
import 'package:analyzer/source/source.dart' show Source;
import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/element/element.dart';
import 'package:analyzer/src/fine/library_manifest.dart'
    show LibraryManifestHandle;
import 'package:analyzer/src/summary2/bundle_reader.dart'
    show BundleReader, LibraryReader;
import 'package:analyzer/src/summary2/linked_element_factory.dart'
    show LinkedElementFactory;
import 'package:analyzer/src/summary2/package_bundle_format.dart'
    show PackageBundleReader;

/// The summary bundles a driver's library contexts read, and what reads the
/// files.
final Expando<({ResourceProvider provider, List<String> paths})> summariesOf =
    Expando('summaries');

/// Whether declarations read from summaries get offsets; tests turn it off
/// to get the exceptions the analyzer throws without them.
bool giveSummaryOffsets = true;

final Expando<bool> _given = Expando('summary offsets given');

/// The bundles a driver's summaries were read into when its collection was
/// opened, by path: the first [readSummariesWithOffsets] of the driver takes
/// them instead of reading and parsing each file again.
final Expando<Map<String, PackageBundleReader>> preReadSummariesOf = Expando(
  'pre-read summaries',
);

/// Makes [driver]'s library context read its summary bundles again, each as
/// its file is now, giving the declarations offsets and the libraries their
/// [manifests].
///
/// The context must not have loaded a library yet. Without [manifests] it
/// does nothing for a context that was given offsets before.
void readSummariesWithOffsets(
  AnalysisDriver driver, {
  Map<Uri, LibraryManifestHandle>? manifests,
}) {
  final LinkedElementFactory factory = driver.libraryContext.elementFactory;
  if (manifests == null && (_given[factory] ?? false)) return;
  _given[factory] = true;
  final (:ResourceProvider provider, :List<String> paths) =
      summariesOf[driver]!;
  // Read when the collection was opened: good for the first library context
  // only; a later one reads the files as they are then.
  final Map<String, PackageBundleReader>? preRead = preReadSummariesOf[driver];
  preReadSummariesOf[driver] = null;
  for (final path in paths) {
    final PackageBundleReader bundle =
        preRead?[path] ??
        PackageBundleReader(provider.getFile(path).readAsBytesSync());
    final Map<Uri, LibraryReader> libraries = BundleReader(
      elementFactory: factory,
      resolutionBytes: bundle.resolutionBytes,
      unitsInformativeBytes: {},
      libraryManifests: manifests ?? {},
    ).libraryMap;
    factory.addLibraries(
      giveSummaryOffsets
          ? {
              for (final MapEntry(:key, :value) in libraries.entries)
                key: _OffsetGivingReader(value),
            }
          : libraries,
    );
  }
}

/// Reads a library as [_reader] does and gives its declarations offsets.
final class _OffsetGivingReader implements LibraryReader {
  _OffsetGivingReader(this._reader);

  final LibraryReader _reader;

  @override
  Uri get uri => _reader.uri;

  @override
  LibraryManifestHandle? get manifest => _reader.manifest;

  @override
  Map<int, FragmentImpl> get idFragmentMap => _reader.idFragmentMap;

  @override
  LibraryElementImpl readElement({required Source librarySource}) {
    final LibraryElementImpl library = _reader.readElement(
      librarySource: librarySource,
    );
    library.internal.fragments.forEach(_giveToUnit);
    return library;
  }
}

// What the analyzer's `InformativeDataApplier` does with the offsets of a
// library it links from source, with one offset for all.

void _giveToUnit(LibraryFragmentImpl unit) {
  for (final InstanceFragmentImpl container in [
    ...unit.classes,
    ...unit.enums,
    ...unit.extensions,
    ...unit.extensionTypes,
    ...unit.mixins,
  ]) {
    container
      ..firstTokenOffset = 0
      ..nameOffset = _ofName(container);
    // The members of `class C = A with B;` are none of its own.
    if (container is ClassFragmentImpl && container.isMixinApplication) {
      continue;
    }
    // They are read when they are first asked for.
    container.deferApplyMembersOffsets(
      () => DeferredResolutionReadingHelper.withoutLoadingResolution(
        () => _giveToMembers(container),
      ),
    );
  }
  _giveToAccessors(unit.getters, unit.setters);
  unit.topLevelVariables.forEach(_giveToVariable);
  for (final TopLevelFunctionFragmentImpl function in unit.functions) {
    function
      ..firstTokenOffset = 0
      ..nameOffset = _ofName(function);
  }
  for (final TypeAliasFragmentImpl alias in unit.typeAliases) {
    alias
      ..firstTokenOffset = 0
      ..nameOffset = _ofName(alias);
  }
}

void _giveToMembers(InstanceFragmentImpl container) {
  container.fields.forEach(_giveToVariable);
  _giveToAccessors(container.getters, container.setters);
  for (final MethodFragmentImpl method in container.methods) {
    method
      ..firstTokenOffset = 0
      ..nameOffset = _ofName(method);
  }
  if (container is! InterfaceFragmentImpl) return;
  for (final ConstructorFragmentImpl constructor in container.constructors) {
    constructor
      ..firstTokenOffset = 0
      ..typeNameOffset = 0
      ..nameOffset = constructor.name == 'new' ? null : 0;
    // The field a parameter declares is known by the parameter's place.
    for (final FormalParameterFragmentImpl parameter
        in constructor.formalParameters) {
      parameter
        ..firstTokenOffset = 0
        ..nameOffset = _ofName(parameter);
    }
  }
}

void _giveToAccessors(
  List<GetterFragmentImpl> getters,
  List<SetterFragmentImpl> setters,
) {
  for (final PropertyAccessorFragmentImpl accessor in [
    ...getters,
    ...setters,
  ]) {
    accessor
      ..firstTokenOffset = 0
      ..nameOffset = _ofName(accessor);
  }
}

void _giveToVariable(PropertyInducingFragmentImpl variable) {
  variable
    ..firstTokenOffset = 0
    ..nameOffset = _ofName(variable);
}

int? _ofName(FragmentImpl declaration) => declaration.name == null ? null : 0;
