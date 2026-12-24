/// Which libraries of an analyze session a change of other libraries' API
/// reaches, told from the requirements the analyzer with fine-grained
/// dependencies stored, without loading the others.
library;

import 'dart:typed_data';

import 'package:analyzer/dart/element/element.dart' show InterfaceElement;
import 'package:analyzer/src/binary/binary_reader.dart' show BinaryReader;
import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/analysis/file_state.dart'
    show LibraryFileKind;
import 'package:analyzer/src/dart/analysis/library_diagnostics.dart'
    show LibraryDiagnosticsBundle;
import 'package:analyzer/src/dart/analysis/library_graph.dart'
    show LibraryCycle;
import 'package:analyzer/src/dart/analysis/session.dart'
    show AnalysisSessionImpl;
import 'package:analyzer/src/dart/element/element.dart'
    show InternalExecutableElement, LibraryElementImpl;
import 'package:analyzer/src/dart/element/inheritance_manager3.dart'
    show InheritanceManager3, Interface, Name;
import 'package:analyzer/src/fine/library_manifest.dart'
    show LibraryManifestHandle;
import 'package:analyzer/src/fine/manifest_id.dart' show ManifestItemId;
import 'package:analyzer/src/fine/requirement_failure.dart'
    show RequirementFailureKindId;
import 'package:analyzer/src/fine/requirements.dart'
    show
        RequirementsManifest,
        RequirementsManifestDigest,
        globalResultRequirements;
import 'package:analyzer/src/summary/api_signature.dart' show Hash;
import 'package:analyzer/src/summary2/linked_element_factory.dart'
    show LinkedElementFactory;
import 'package:analyzer/src/util/performance/operation_performance.dart'
    show OperationPerformanceImpl;

import 'analysis_cache.dart' show SaltedByteStore, StoredEntry;
import 'library_loading.dart' show libraryOfFile, loadLibrary;

/// What the linked cycles and the diagnostics of a session's libraries
/// require of other libraries.
///
/// The analyzer stores with each the hash of the manifest of every library
/// it used, and takes it again while those hashes are the same (a digest).
/// So once all of them held, only those that used a library whose hash
/// changed since may not hold. Of these the requirements are checked against
/// the changed libraries alone, the others being what they were, and only
/// those whose requirements do not hold are loaded and asked about.
final class LibraryRequirements {
  LibraryRequirements(this._store);

  /// Where the analyzer keeps what the requirements are stored with.
  final SaltedByteStore _store;

  /// The last digest stored or read for each linked cycle, by its key.
  final Map<String, _Digest> _ofCycles = {};

  /// The digest that held for each library's diagnostics when last asked
  /// for, by the path of its library file; none for diagnostics the analyzer
  /// must check further each time.
  final Map<String, _Digest> _ofDiagnostics = {};

  /// The API of each cycle's own files when last loaded, by its key. Its
  /// digest does not cover them: an edit of a file may change what another's
  /// directive means.
  final Map<String, String> _signatures = {};

  /// The hash of each source library's manifest when last loaded.
  final Map<Uri, Hash> _hashes = {};

  _Digest? _diagnostics;

  /// The cycle [reachedBy] is loading, the only one whose link may be one
  /// that was replaced. A part without a library the analyzer loads as a
  /// library of its own, twice over, and must find the link it just stored:
  /// it cannot link a library it has.
  LibraryCycle? _loading;

  /// The cycles the last [reachedBy] loaded.
  int lastLoaded = 0;

  /// The cycles and the diagnostics the last [reachedBy] checked the
  /// requirements of.
  int lastChecked = 0;

  /// Takes note of the store's entry of [key], when it is a digest.
  void sawEntry(String key, Uint8List bytes) {
    if (key.endsWith(_cycleDigest)) {
      _ofCycles[key] = _Digest(key, _store.library, bytes);
    } else if (key.endsWith(_diagnosticsDigest)) {
      _diagnostics = _Digest(key, _store.library, bytes);
    }
  }

  /// Has the store give [driver] an entry that was replaced once that holds
  /// again and the one that replaced it does not.
  void useReplaced(AnalysisDriver driver) {
    _store.takesReplaced =
        (String key, {required StoredEntry was, required StoredEntry now}) {
          // The driver makes another for a new library context.
          final LinkedElementFactory factory =
              driver.libraryContext.elementFactory;
          final _Entry Function(Uint8List) read = key.endsWith('.linked')
              ? _readCycle
              : _readDiagnostics;
          final LibraryCycle? cycle = _loading;
          if (key.endsWith('.linked') && key != cycle?.linkedKey) return false;
          bool ofFiles(_Entry entry) =>
              entry.signature == null ||
              entry.signature == cycle!.nonTransitiveApiSignature;
          bool digestHolds(StoredEntry stored, _Entry entry) {
            final RequirementsManifestDigest digest =
                RequirementsManifestDigest.fromBytes(stored.digest);
            return digest.bundleId == entry.id && digest.isSatisfied(factory);
          }

          final _Entry newer = read(now.entry);
          if (ofFiles(newer) && digestHolds(now, newer)) return false;
          final _Entry older = read(was.entry);
          return ofFiles(older) &&
              (digestHolds(was, older) ||
                  RequirementsManifest.fromBytes(
                        older.requirements,
                      ).isSatisfied(
                        elementFactory: factory,
                        performance: OperationPerformanceImpl('requirements'),
                      ) ==
                      null);
        };
  }

  /// Asks [driver] for the diagnostics of the library file at [path] with
  /// [ask], and keeps the digest they were stored with, if it holds: the
  /// analyzer may answer from an entry that has none, leaving an old one.
  ///
  /// The library must be loaded before: [_InterfacesOfChecked] is there for all
  /// that [ask] does, and linking would leave interfaces in it that the check
  /// notes nothing of.
  Future<T> diagnosticsOf<T>(
    String path,
    AnalysisDriver driver,
    Future<T> Function() ask,
  ) async {
    _diagnostics = null;
    final AnalysisSessionImpl session =
        driver.libraryContext.elementFactory.analysisSession;
    final InheritanceManager3 shared = session.inheritanceManager;
    session.inheritanceManager = _InterfacesOfChecked(
      shared,
      libraryOfFile(driver, path).file.uri,
    );
    final T result;
    try {
      result = await ask();
    } finally {
      session.inheritanceManager = shared;
    }
    _forgetReading(driver.libraryContext.elementFactory);
    final _Digest? digest = _diagnostics;
    if (digest != null && digest.holds(driver.libraryContext.elementFactory)) {
      _ofDiagnostics[path] = digest;
    } else {
      _ofDiagnostics.remove(path);
    }
    return result;
  }

  /// Stores the digest of what was just asked for again, when it says that the
  /// analyzer must look each time only because it read something back.
  ///
  /// The analyzer reads a constant or an annotation that names an import
  /// prefix by way of the files of its library, and notes that as a use of
  /// them nothing can tell the state of. Nothing else asks another library for
  /// its files while one is checked. The other requirements are complete, the
  /// constant among them, but for one: nothing says that an import was
  /// deferred, and with it a constant no constant. So what uses a library with
  /// a deferred import is looked at each time.
  void _forgetReading(LinkedElementFactory factory) {
    final _Digest? digest = _diagnostics;
    if (digest == null) return;
    final Uint8List? digestBytes = _store.getChosen(digest.key);
    if (digestBytes == null) return;
    final RequirementsManifestDigest now = RequirementsManifestDigest.fromBytes(
      digestBytes,
    );
    if (!now.hasOpaqueApiUses) return;
    final Uint8List? entryBytes = _store.getChosen(digest.entryKey);
    if (entryBytes == null) return;
    final _Entry entry = _readDiagnostics(entryBytes);
    final bool onlyRead = RequirementsManifest.fromBytes(entry.requirements)
        .opaqueApiUses
        .every(
          (use) =>
              use.kindId == RequirementFailureKindId.opaqueFragments &&
              use.targetRuntimeType == 'LibraryElementImpl' &&
              use.methodName == 'fragments',
        );
    if (now.bundleId != entry.id || !onlyRead) return;
    if (now.libraryHashes.keys.any((uri) => _importsDeferred(factory, uri))) {
      return;
    }
    // Tells [sawEntry].
    _store.putGet(
      digest.key,
      RequirementsManifestDigest(
        bundleId: now.bundleId,
        hasOpaqueApiUses: false,
        libraryHashes: now.libraryHashes,
      ).toBytes(),
    );
  }

  static bool _importsDeferred(LinkedElementFactory factory, Uri uri) =>
      factory
          .libraryOfUri(uri)
          ?.internal
          .fragments
          .any(
            (fragment) => fragment.libraryImports.any(
              (import) => import.prefix?.isDeferred ?? false,
            ),
          ) ??
      false;

  /// Keeps the manifest hashes of the source libraries that [driver] has
  /// loaded, beside those of others kept before: when it lets go of some while
  /// it loads the rest, this is called each time. [reachedBy] takes a library
  /// whose hash is not known for one that changed.
  void keepHashes(AnalysisDriver driver) {
    final LinkedElementFactory factory = driver.libraryContext.elementFactory;
    for (final LibraryFileKind library in _librariesOf(driver)) {
      final Uri uri = library.file.uri;
      final Hash? hash = factory.libraryManifests[uri]?.hashForRequirements;
      if (hash != null) _hashes[uri] = hash;
      final LibraryCycle cycle = library.libraryCycle;
      _signatures[_digestKey(cycle)] = cycle.nonTransitiveApiSignature;
    }
  }

  /// The files whose diagnostics may not be those last asked for, now that
  /// the manifests of the bundle libraries [changed] and the contents of the
  /// source libraries [edited], and nothing else, have changed.
  ///
  /// Loads the cycles whose requirements of a changed library do not hold,
  /// which links them, and goes on from the libraries whose own manifest
  /// changed by that.
  Future<Set<String>> reachedBy(
    AnalysisDriver driver, {
    Set<Uri> changed = const {},
    Set<LibraryFileKind> edited = const {},
  }) async {
    final others = <Uri>{...changed};
    final List<LibraryFileKind> libraries = _librariesOf(driver);
    // Dependencies first: a cycle is made after those it depends on.
    final List<LibraryCycle> cycles = <LibraryCycle>{
      for (final LibraryFileKind library in libraries) library.libraryCycle,
    }.toList()..sort((a, b) => a.id.compareTo(b.id));
    // An edit may give a file another cycle and a later one the first again,
    // whose digest would be an old one.
    final keys = <String>{for (final cycle in cycles) _digestKey(cycle)};
    _ofCycles.removeWhere((key, _) => !keys.contains(key));
    final own = <LibraryCycle>{
      for (final library in edited) library.libraryCycle,
      for (final cycle in cycles)
        if (_signatures[_digestKey(cycle)] != cycle.nonTransitiveApiSignature)
          cycle,
    };
    final loaded = <LibraryCycle>{};
    lastChecked = 0;
    for (var more = true; more;) {
      more = false;
      for (final cycle in cycles) {
        if (loaded.contains(cycle)) continue;
        final _Digest? digest = _ofCycles[_digestKey(cycle)];
        if (digest != null &&
            !own.contains(cycle) &&
            (!digest.uses(others) ||
                _stillHolds(driver, digest, others, _readCycle))) {
          continue;
        }
        loaded.add(cycle);
        _signatures[_digestKey(cycle)] = cycle.nonTransitiveApiSignature;
        _loading = cycle;
        loadLibrary(driver, cycle.libraries.first.file.path);
        _loading = null;
        final LinkedElementFactory factory =
            driver.libraryContext.elementFactory;
        for (final LibraryFileKind library in cycle.libraries) {
          final Uri uri = library.file.uri;
          final Hash? hash = factory.libraryManifests[uri]?.hashForRequirements;
          if (hash != null && hash == _hashes[uri]) continue;
          if (hash != null) _hashes[uri] = hash;
          others.add(uri);
          more = true;
        }
      }
    }
    lastLoaded = loaded.length;
    return {
      for (final library in libraries)
        if (own.contains(library.libraryCycle) ||
            others.contains(library.file.uri) ||
            !_diagnosticsHold(driver, library.file.path, others))
          for (final file in library.files) file.path,
    };
  }

  bool _diagnosticsHold(AnalysisDriver driver, String path, Set<Uri> others) {
    final _Digest? digest = _ofDiagnostics[path];
    if (digest == null) return false;
    if (!digest.uses(others)) return true;
    if (!_stillHolds(driver, digest, others, _readDiagnostics)) return false;
    _ofDiagnostics[path] = _diagnostics!;
    return true;
  }

  /// Whether the requirements of the entry [digest] is of hold, as the
  /// analyzer checks them, though the libraries [others] changed; stores the
  /// digest that says so, as it does.
  ///
  /// What the entry requires of any other library held when the digest did.
  bool _stillHolds(
    AnalysisDriver driver,
    _Digest digest,
    Set<Uri> others,
    _Entry Function(Uint8List bytes) read,
  ) {
    if (digest.opaque) return false;
    lastChecked++;
    final String library = _store.library;
    _store.library = digest.library;
    try {
      // Not one it replaced: [digest] says nothing of that.
      final Uint8List? entryBytes = _store.getChosen(digest.entryKey);
      final Uint8List? digestBytes = _store.getChosen(digest.key);
      if (entryBytes == null || digestBytes == null) return false;
      final _Entry entry = read(entryBytes);
      final RequirementsManifestDigest was =
          RequirementsManifestDigest.fromBytes(digestBytes);
      if (was.bundleId != entry.id) return false;
      final LinkedElementFactory factory = driver.libraryContext.elementFactory;
      final all = RequirementsManifest.fromBytes(entry.requirements);
      final bool exportsChanged = all.exportRequirements.any(
        (exporting) => exporting.exports.any(
          (export) =>
              others.contains(export.exportedUri) &&
              export.isSatisfied(
                    elementFactory: factory,
                    declaredTopNames: exporting.declaredTopNames,
                  ) !=
                  null,
        ),
      );
      if (exportsChanged) return false;
      final ofOthers = RequirementsManifest();
      for (final MapEntry(key: uri, :value) in all.libraries.entries) {
        if (others.contains(uri)) ofOthers.libraries[uri] = value;
      }
      final same =
          ofOthers.isSatisfied(
            elementFactory: factory,
            performance: OperationPerformanceImpl('requirements'),
          ) ==
          null;
      if (!same) return false;
      final now = RequirementsManifestDigest(
        bundleId: was.bundleId,
        hasOpaqueApiUses: false,
        libraryHashes: {
          for (final MapEntry(key: uri, value: hash)
              in was.libraryHashes.entries)
            uri: others.contains(uri)
                ? factory.libraryManifests[uri]!.hashForRequirements
                : hash,
        },
      );
      // Tells [sawEntry].
      _store.putGet(digest.key, now.toBytes());
      return true;
    } finally {
      _store.library = library;
    }
  }

  /// Reads a stored cycle up to its requirements: the API signature of its
  /// files, its ID, then they.
  static _Entry _readCycle(Uint8List bytes) {
    final reader = BinaryReader(bytes)..initFromTableTrailer();
    return (
      signature: reader.readStringUtf8(),
      id: ManifestItemId.read(reader),
      requirements: reader.readUint8List(),
    );
  }

  static _Entry _readDiagnostics(Uint8List bytes) {
    final bundle = LibraryDiagnosticsBundle.fromBytes(bytes);
    return (
      signature: null,
      id: bundle.id,
      requirements: bundle.requirementsBytes,
    );
  }

  static String _digestKey(LibraryCycle cycle) => '${cycle.linkedKey}.digest';

  static List<LibraryFileKind> _librariesOf(AnalysisDriver driver) => [
    for (final file in driver.fsState.knownFiles)
      if (file.kind case final LibraryFileKind library) library,
  ];
}

/// Notes the same requirements for a library whatever was asked before.
///
/// The analyzer computes the interface of a class once, and notes for the
/// library that asks first that it uses every member of the class and of its
/// supertypes. Usually that is done as the libraries are linked, but not for
/// those read back from what was linked: then an edit of one member would
/// reach many libraries that do not use it.
///
/// What is asked of the class is noted still. The classes of a library that is
/// linked are the exception: of these nothing is noted, so what their
/// interfaces are made of must be. Those of one that is checked are computed
/// by [_InterfacesOfChecked].
final class SameRequirements extends InheritanceManager3 {
  SameRequirements(this._factory);

  final LinkedElementFactory _factory;

  @override
  Interface getInterface(InterfaceElement element) {
    _compute(element);
    return super.getInterface(element);
  }

  @override
  InternalExecutableElement? getMember(
    InterfaceElement element,
    Name name, {
    bool concrete = false,
    int forMixinIndex = -1,
    bool forSuper = false,
  }) {
    _compute(element);
    return super.getMember(
      element,
      name,
      concrete: concrete,
      forMixinIndex: forMixinIndex,
      forSuper: forSuper,
    );
  }

  void _compute(InterfaceElement element) {
    final RequirementsManifest? recording = globalResultRequirements;
    if (recording == null) return;
    final library = element.library as LibraryElementImpl;
    // The factory gets the manifest of one that is linked at the end.
    final LibraryManifestHandle? manifest = library.manifest;
    if (manifest == null ||
        !identical(manifest, _factory.libraryManifests[library.uri])) {
      return;
    }
    globalResultRequirements = null;
    try {
      super.getInterface(element);
    } finally {
      globalResultRequirements = recording;
    }
  }
}

/// Computes the interfaces of the classes of the library that is checked as it
/// is checked, and takes all others from what the session keeps.
///
/// The analyzer notes that the diagnostics of a class depend on the interfaces
/// of its supertypes only as it computes that of the class. Usually it did
/// that before, as it linked the library or checked another: then the finding
/// that two supertypes do not agree on a member would outlive the edit that
/// makes them agree.
final class _InterfacesOfChecked extends InheritanceManager3 {
  _InterfacesOfChecked(this._shared, this._checked);

  final InheritanceManager3 _shared;
  final Uri _checked;

  bool _isOwn(InterfaceElement element) => element.library.uri == _checked;

  @override
  Interface getInterface(InterfaceElement element) => _isOwn(element)
      ? super.getInterface(element)
      : _shared.getInterface(element);

  @override
  InternalExecutableElement? getMember(
    InterfaceElement element,
    Name name, {
    bool concrete = false,
    int forMixinIndex = -1,
    bool forSuper = false,
  }) => _isOwn(element)
      ? super.getMember(
          element,
          name,
          concrete: concrete,
          forMixinIndex: forMixinIndex,
          forSuper: forSuper,
        )
      : _shared.getMember(
          element,
          name,
          concrete: concrete,
          forMixinIndex: forMixinIndex,
          forSuper: forSuper,
        );

  @override
  void removeOfLibraries(Set<Uri> uriSet) {
    super.removeOfLibraries(uriSet);
    _shared.removeOfLibraries(uriSet);
  }
}

/// What was stored with its requirements, by the ID its digest names, and
/// for a linked cycle the API signature of its files.
typedef _Entry = ({
  String? signature,
  ManifestItemId id,
  Uint8List requirements,
});

const String _cycleDigest = '.linked.digest';
const String _diagnosticsDigest = '.resolved2.digest';

/// A stored digest, read when first asked.
final class _Digest {
  _Digest(this.key, this.library, Uint8List this._bytes);

  /// What the analyzer asked the store for, and [SaltedByteStore.library]
  /// then.
  final String key;
  final String library;

  /// The key of what it was stored for.
  String get entryKey => key.substring(0, key.length - '.digest'.length);

  Uint8List? _bytes;
  late final bool _opaque;
  late final List<Uri> _libraries;

  /// Whether what it was stored for used one of [libraries], or may have.
  bool uses(Set<Uri> libraries) {
    _read();
    return _opaque || _libraries.any(libraries.contains);
  }

  /// Whether the analyzer must look at what it was stored for each time.
  bool get opaque {
    _read();
    return _opaque;
  }

  /// Whether the analyzer takes what it was stored for as it is.
  bool holds(LinkedElementFactory factory) =>
      _read()?.isSatisfied(factory) ?? false;

  /// The digest itself the first time only: after that, what [uses] needs.
  RequirementsManifestDigest? _read() {
    final Uint8List? bytes = _bytes;
    if (bytes == null) return null;
    _bytes = null;
    final reader = BinaryReader(bytes)..initFromTableTrailer();
    final digest = RequirementsManifestDigest.read(reader);
    _opaque = digest.hasOpaqueApiUses;
    _libraries = digest.libraryHashes.keys.toList(growable: false);
    return digest;
  }
}
