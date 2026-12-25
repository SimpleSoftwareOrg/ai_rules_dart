/// The API manifests of the libraries an analysis context reads from
/// summary bundles, which fine-grained dependencies check requirements
/// against (see `analysis_cache.dart`).
///
/// The analyzer builds manifests only for libraries it links from source.
/// [BundleManifests] builds them for bundle libraries, all as one library
/// cycle, since those refer only to each other. When a dependency's summary
/// changes it builds again only those of the libraries the change reaches.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/src/binary/binary_reader.dart' show BinaryReader;
import 'package:analyzer/src/binary/binary_writer.dart' show BinaryWriter;
import 'package:analyzer/src/dart/analysis/byte_store.dart' show ByteStore;
import 'package:analyzer/src/dart/element/element.dart'
    show
        ElementImpl,
        InstanceElementImpl,
        InterfaceElementImpl,
        LibraryElementImpl;
import 'package:analyzer/src/fine/library_manifest.dart'
    show LibraryManifest, LibraryManifestBuilder, LibraryManifestHandle;
import 'package:analyzer/src/fine/lookup_name.dart' show LookupName;
import 'package:analyzer/src/fine/manifest_context.dart' show MatchContext;
import 'package:analyzer/src/fine/manifest_id.dart'
    show ManifestIdTableBuilder, ManifestItemId;
import 'package:analyzer/src/fine/manifest_item.dart';
import 'package:analyzer/src/fine/manifest_type.dart'
    show ManifestInterfaceType, ManifestType;
import 'package:analyzer/src/summary2/linked_element_factory.dart'
    show LinkedElementFactory;
import 'package:analyzer/src/util/performance/operation_performance.dart'
    show OperationPerformanceImpl;

import 'analysis_cache.dart' show bundleManifestChangesKey, bundleManifestsKey;

/// The manifests of one analysis context's bundle libraries.
final class BundleManifests {
  BundleManifests({required this.uris, required this.store});

  /// Every library of the context's bundles, the SDK's included.
  final List<Uri> uris;

  /// Where the manifests are kept, so that a later context of the same
  /// bundles gives the declarations it finds unchanged their old IDs: the
  /// entries an earlier one stored check requirements against those IDs.
  final ByteStore? store;

  /// The manifests the last library context was given, and non-SDK library
  /// manifests as bytes: the builder changes the manifests it starts from, so
  /// it is given copies. SDK (`dart:*`) manifests are only serialized lazily
  /// when writing the base cache entry (`_writeBase`), never pinned in `_bytes`.
  Map<Uri, LibraryManifestHandle> _handles = {};
  final Map<Uri, Uint8List> _bytes = {};

  /// The libraries declaring a supertype of a class of each library, for
  /// the libraries that have any outside themselves and the SDK.
  final Map<Uri, Set<Uri>> _supertypeLibraries = {};

  /// The libraries outside the SDK that declare a name more than once. The
  /// manifest says nothing of such a declaration but that it is one.
  final Set<Uri> _conflicting = {};

  /// What tells the entry of [bundleManifestsKey] this context read or wrote
  /// from another's, and the libraries whose manifest is another since.
  String _base = '';
  final Set<Uri> _sinceBase = {};

  /// The libraries the last [attach] built manifests of.
  int lastBuilt = 0;

  /// The libraries whose manifest the last [attach] changed.
  Set<Uri> lastChanged = const {};

  /// The manifest of each library, as the last [attach] gave them.
  Map<Uri, LibraryManifestHandle> get handles => _handles;

  /// Gives [factory]'s bundle libraries their manifests, unless it has them.
  ///
  /// [changed] are the bundle libraries whose own declarations may be others
  /// than when [attach] was last called; a library left out has the same.
  void attach(LinkedElementFactory factory, {Set<Uri> changed = const {}}) {
    if (factory.libraryManifests.containsKey(_dartCoreUri)) return;
    factory.createTypeProviders(
      factory.dartCoreElement,
      factory.dartAsyncElement,
    );
    lastBuilt = 0;
    lastChanged = {};
    if (_handles.isEmpty) {
      _keep(_build(factory, uris.toSet(), _readStored()));
      _writeBase();
    } else if (changed.isEmpty) {
      _giveKept(factory, const {});
    } else {
      _giveKept(factory, changed);
      final Map<Uri, LibraryManifestHandle>? some = _buildReached(
        factory,
        changed,
      );
      if (some != null) {
        _keep(some);
        _writeChanges();
      } else {
        // The SDK's libraries refer only to each other.
        _keep(
          _build(factory, {
            for (final Uri uri in uris)
              if (!uri.isScheme('dart')) uri,
          }, _copyOf),
        );
        _writeBase();
      }
    }
    factory.libraryManifests.addAll(_handles);
  }

  LibraryManifest? _copyOf(Uri uri) {
    final Uint8List? bytes = _bytes[uri];
    return bytes == null ? null : LibraryManifest.fromBytes(bytes);
  }

  void _giveKept(LinkedElementFactory factory, Set<Uri> except) {
    for (final MapEntry(:key, :value) in _handles.entries) {
      if (!except.contains(key)) factory.libraryOfUri2(key).manifest = value;
    }
  }

  /// Builds the manifests of [libraries] against those the others have.
  Map<Uri, LibraryManifestHandle> _build(
    LinkedElementFactory factory,
    Set<Uri> libraries,
    LibraryManifest? Function(Uri uri) input,
  ) {
    lastBuilt += libraries.length;
    return _BundleManifestBuilder(
      factory,
      [
        // In the order of a full build, which IDs may depend on.
        for (final Uri uri in uris)
          if (libraries.contains(uri)) factory.libraryOfUri2(uri),
      ],
      {for (final Uri uri in libraries) uri: ?input(uri)},
    ).build();
  }

  /// Builds the manifests of [changed] and of every library whose manifest
  /// theirs reach, or returns null when all must be built.
  ///
  /// A library whose own declarations did not change has the manifest it had
  /// unless one of these holds, so a library is built again until none does:
  ///
  /// * a class of it has a supertype in a library whose manifest changed:
  ///   its interface has the IDs of the members it inherits;
  /// * it refers to a declaration that has another ID: by the ID (what it
  ///   exports and inherits), or by library and name (its types, constants
  ///   and annotations).
  ///
  /// A type whose own ID changed (its supertypes, type parameters or
  /// modifiers) may change which of two inherited signatures wins in a class
  /// naming neither, so then all are built; as they are when a library
  /// declares a name twice, an error after which its manifest does not say
  /// what it depends on.
  Map<Uri, LibraryManifestHandle>? _buildReached(
    LinkedElementFactory factory,
    Set<Uri> changed,
  ) {
    if (_conflicting.isNotEmpty) return null;
    var reached = {...changed};
    while (reached.length <= uris.length ~/ 2) {
      final Map<Uri, LibraryManifestHandle> built = _build(
        factory,
        reached,
        _copyOf,
      );
      final others = <Uri>{};
      final gone = _GoneDeclarations();
      for (final MapEntry(key: uri, value: handle) in built.entries) {
        final LibraryManifest? was = _copyOf(uri);
        if (was == null) return null;
        if (was.hashForRequirements == handle.hashForRequirements) continue;
        others.add(uri);
        if (_hasConflicts(handle.instance)) return null;
        if (!gone.add(uri, was, handle.instance)) return null;
      }
      final more = <Uri>{
        for (final MapEntry(:key, :value) in _supertypeLibraries.entries)
          if (!reached.contains(key) && value.any(others.contains)) key,
      };
      if (!gone.isEmpty) {
        for (final MapEntry(:key, :value) in _bytes.entries) {
          if (!reached.contains(key) &&
              !more.contains(key) &&
              !key.isScheme('dart') &&
              gone.usedBy(value)) {
            more.add(key);
          }
        }
      }
      if (more.isEmpty) return built;
      reached = {...reached, ...more};
    }
    return null;
  }

  /// Takes [built] as the manifests of their libraries.
  void _keep(Map<Uri, LibraryManifestHandle> built) {
    for (final MapEntry(key: uri, value: handle) in built.entries) {
      if (_handles[uri]?.hashForRequirements != handle.hashForRequirements) {
        lastChanged.add(uri);
      }
    }
    _handles = {..._handles, ...built};
    for (final MapEntry(key: uri, value: handle) in built.entries) {
      if (uri.isScheme('dart')) continue;
      final LibraryManifest manifest = handle.instance;
      _bytes[uri] = manifest.toBytes();
      _sinceBase.add(uri);
      if (_hasConflicts(manifest)) {
        _conflicting.add(uri);
      } else {
        _conflicting.remove(uri);
      }
      final Set<Uri> supertypes = _supertypeLibrariesOf(manifest)..remove(uri);
      if (supertypes.isEmpty) {
        _supertypeLibraries.remove(uri);
      } else {
        _supertypeLibraries[uri] = supertypes;
      }
    }
  }

  /// The manifests an earlier context of the same bundles stored.
  LibraryManifest? Function(Uri uri) _readStored() {
    final ByteStore? store = this.store;
    if (store == null) return (_) => null;
    final ({String base, Map<Uri, Uint8List> manifests})? all = _read(
      store,
      bundleManifestsKey,
    );
    if (all == null) return (_) => null;
    final ({String base, Map<Uri, Uint8List> manifests})? since = _read(
      store,
      bundleManifestChangesKey,
    );
    final Map<Uri, Uint8List> stored = {
      ...all.manifests,
      // Those of another base may name IDs this one's do not have.
      if (since != null && since.base == all.base) ...since.manifests,
    };
    return (uri) {
      final Uint8List? bytes = stored[uri];
      return bytes == null ? null : LibraryManifest.fromBytes(bytes);
    };
  }

  void _writeBase() {
    final ByteStore? store = this.store;
    if (store == null) {
      _sinceBase.clear();
      return;
    }
    final id = ManifestItemId.generate();
    _base = '${id.hi32}.${id.lo32}';
    _sinceBase.clear();
    _write(store, bundleManifestsKey, {
      for (final MapEntry(key: uri, value: handle) in _handles.entries)
        uri: _bytes[uri] ?? handle.instance.toBytes(),
    });
  }

  void _writeChanges() {
    final ByteStore? store = this.store;
    if (store == null) return;
    _write(store, bundleManifestChangesKey, {
      for (final Uri uri in _sinceBase) uri: _bytes[uri]!,
    });
  }

  void _write(ByteStore store, String key, Map<Uri, Uint8List> manifests) {
    final writer = BinaryWriter();
    writer
      ..writeStringReference(_base)
      ..writeMap(
        manifests,
        writeKey: writer.writeUri,
        writeValue: writer.writeUint8List,
      )
      ..writeTableTrailer();
    store.putGet(key, writer.takeBytes());
  }

  static ({String base, Map<Uri, Uint8List> manifests})? _read(
    ByteStore store,
    String key,
  ) {
    final Uint8List? bytes = store.get(key);
    if (bytes == null) return null;
    try {
      final reader = BinaryReader(bytes)..initFromTableTrailer();
      return (
        base: reader.readStringReference(),
        manifests: reader.readMap(
          readKey: reader.readUri,
          readValue: reader.readUint8List,
        ),
      );
    } on Object {
      // Unreadable: the manifests are built anew, with new IDs.
      return null;
    } finally {
      store.release([key]);
    }
  }

  /// Each library's manifest as bytes, for tests.
  Map<Uri, Uint8List> get bytesForTesting => {..._bytes};

  /// The manifests building all of them from those in [from] gives, as
  /// bytes: what [attach] gives must be the same but for the new IDs.
  Map<Uri, Uint8List> buildAllForTesting(
    LinkedElementFactory factory,
    Map<Uri, Uint8List> from,
  ) {
    // As for [attach], the factory has none yet.
    final Map<Uri, LibraryManifestHandle> given = {...factory.libraryManifests};
    factory.libraryManifests.clear();
    final Map<Uri, LibraryManifestHandle> built = _build(factory, {
      for (final Uri uri in uris)
        if (!uri.isScheme('dart')) uri,
    }, (uri) => LibraryManifest.fromBytes(from[uri]!));
    factory.libraryManifests.addAll(given);
    _giveKept(factory, const {});
    return {
      for (final MapEntry(:key, :value) in built.entries)
        key: value.instance.toBytes(),
    };
  }
}

final Uri _dartCoreUri = Uri.parse('dart:core');

/// The libraries other than the SDK's that declare a supertype a class of
/// [manifest] names.
Set<Uri> _supertypeLibrariesOf(LibraryManifest manifest) {
  final libraries = <Uri>{};
  void addTypes(Iterable<ManifestType?> types) {
    for (final type in types) {
      if (type is! ManifestInterfaceType) continue;
      final Uri uri = type.element.libraryUri;
      if (!uri.isScheme('dart')) libraries.add(uri);
    }
  }

  for (final InterfaceItem item in _interfacesOf(manifest)) {
    addTypes([item.supertype]);
    addTypes(item.interfaces);
    addTypes(item.mixins);
    if (item is MixinItem) addTypes(item.superclassConstraints);
  }
  return libraries;
}

bool _hasConflicts(LibraryManifest manifest) =>
    manifest.declaredConflicts.isNotEmpty ||
    _interfacesOf(manifest).any((i) => i.declaredConflicts.isNotEmpty) ||
    manifest.declaredExtensions.values.any(
      (e) => e.declaredConflicts.isNotEmpty,
    );

Iterable<InterfaceItem> _interfacesOf(LibraryManifest manifest) => [
  ...manifest.declaredClasses.values,
  ...manifest.declaredEnums.values,
  ...manifest.declaredExtensionTypes.values,
  ...manifest.declaredMixins.values,
];

/// The declarations whose ID is gone from the manifest of their library,
/// because they are gone or mean something else.
final class _GoneDeclarations {
  final Set<ManifestItemId> _ids = {};

  /// Each declaration's top-level name and, for a member, its own, by the
  /// library's URI.
  final Map<String, List<(String, String?)>> _names = {};

  bool get isEmpty => _ids.isEmpty;

  /// Adds those [was], the manifest of library [uri], has and [now] does
  /// not; false when one of them is a type.
  bool add(Uri uri, LibraryManifest was, LibraryManifest now) {
    final Map<ManifestItemId, _Declaration> had = _declarationsOf(was);
    final Map<ManifestItemId, _Declaration> has = _declarationsOf(now);
    for (final MapEntry(key: id, value: declaration) in had.entries) {
      if (has.containsKey(id)) continue;
      if (declaration.isType) return false;
      _ids.add(id);
      _names.putIfAbsent('$uri', () => []).add((
        declaration.name,
        declaration.member,
      ));
    }
    return true;
  }

  /// Whether a manifest written as [bytes] may refer to one of them.
  ///
  /// Its tables hold every ID and every string it names: a declaration of
  /// another library it names by ID, or by the library's URI and the names.
  bool usedBy(Uint8List bytes) {
    final reader = BinaryReader(bytes)..initFromTableTrailer();
    final tables = ByteData.sublistView(bytes);
    final int idsAt = tables.getUint32(bytes.length - 8);
    final int stringsAt = tables.getUint32(bytes.length - 4);
    reader.offset = idsAt;
    if (ManifestIdTableBuilder.readTable(reader).any(_ids.contains)) {
      return true;
    }
    reader.offset = stringsAt;
    int at = stringsAt - reader.readUint30();
    final strings = <String>{};
    for (int n = reader.readUint30(); n > 0; n--) {
      final int length = reader.readUint30();
      strings.add(
        utf8.decode(
          Uint8List.sublistView(bytes, at, at + length),
          allowMalformed: true,
        ),
      );
      at += length;
    }
    return _names.entries.any(
      (e) =>
          strings.contains(e.key) &&
          e.value.any(
            (d) =>
                strings.contains(d.$1) &&
                (d.$2 == null || strings.contains(d.$2)),
          ),
    );
  }
}

typedef _Declaration = ({String name, String? member, bool isType});

/// The IDs [manifest] gives to the declarations of its library.
Map<ManifestItemId, _Declaration> _declarationsOf(LibraryManifest manifest) {
  final ids = <ManifestItemId, _Declaration>{};
  void add(Map<LookupName, ManifestItem> items, {bool types = false}) {
    for (final MapEntry(key: name, value: item) in items.entries) {
      final String top = name.asString;
      ids[item.id] = (name: top, member: null, isType: types);
      if (item is! InstanceItem) continue;
      void addMember(LookupName name, ManifestItemId id) =>
          ids[id] = (name: top, member: name.asString, isType: false);
      for (final Map<LookupName, ManifestItem> members in [
        item.declaredFields,
        item.declaredGetters,
        item.declaredSetters,
        item.declaredMethods,
        item.declaredConstructors,
      ]) {
        members.forEach((name, member) => addMember(name, member.id));
      }
      if (item is InterfaceItem) {
        // Members it inherits under more than one signature, whose IDs are
        // its own; the name is in its interface.
        final Set<ManifestItemId> combined = item.interface.combinedIds.values
            .toSet();
        item.interface.map.forEach((name, id) {
          if (combined.contains(id)) addMember(name, id);
        });
      }
    }
  }

  add(manifest.declaredClasses, types: true);
  add(manifest.declaredEnums, types: true);
  add(manifest.declaredExtensionTypes, types: true);
  add(manifest.declaredMixins, types: true);
  add(manifest.declaredTypeAliases, types: true);
  add(manifest.declaredExtensions);
  add(manifest.declaredGetters);
  add(manifest.declaredSetters);
  add(manifest.declaredFunctions);
  add(manifest.declaredVariables);
  return ids;
}

/// Builds the manifests of a library cycle as the analyzer does, but for the
/// declarations its [LibraryManifestBuilder] leaves the ID they had.
///
/// It goes over the declarations once, and gives those a new ID that use one
/// it gave a new ID before. When `A a()` comes before `class A implements B`,
/// and what `B` implements is edited, `a` keeps its ID, and with it every
/// library that asked for `a` its findings.
class _ManifestBuilder extends LibraryManifestBuilder {
  _ManifestBuilder(
    LinkedElementFactory factory,
    this._libraries,
    Map<Uri, LibraryManifest> inputManifests,
  ) : super(
        elementFactory: factory,
        inputLibraries: [],
        inputManifests: inputManifests,
      );

  final List<LibraryElementImpl> _libraries;

  @override
  List<LibraryElementImpl> get libraryElements => _libraries;

  Map<Uri, LibraryManifestHandle> build() {
    final before = _BeforeItems(() => _missed().forEach(declaredItems.remove));
    final Map<Uri, LibraryManifestHandle> built = computeManifests(
      performance: before,
    );
    before.checkRan();
    return built;
  }

  /// As [build], or null when the analyzer's own are right.
  Map<Uri, LibraryManifestHandle>? buildIfMissed() {
    final before = _BeforeItems(() {
      final Set<Element> missed = _missed();
      if (missed.isEmpty) throw const _NothingMissed();
      missed.forEach(declaredItems.remove);
    });
    try {
      final Map<Uri, LibraryManifestHandle> built = computeManifests(
        performance: before,
      );
      before.checkRan();
      return built;
    } on _NothingMissed {
      return null;
    }
  }

  /// The declarations that keep their item, and use one that does not.
  Set<Element> _missed() {
    manifestSecondPassRunsForTesting++;
    final changed = <Element>[];
    for (final LibraryElementImpl library in _libraries) {
      for (final (ElementImpl element, List<ElementImpl> members)
          in _declarationsIn(library)) {
        if (declaredItems[element] == null) {
          changed.addAll([element, ...members]);
        } else {
          for (final member in members) {
            if (declaredItems[member] == null) changed.add(member);
          }
        }
      }
    }
    if (changed.isEmpty) return const {};

    final users = Map<Element, List<Element>>.identity();
    MatchContext? look(ElementImpl element, MatchContext? parent) {
      final context = MatchContext(parent: parent);
      final ManifestItem? item = declaredItems[element];
      if (item == null || !item.match(context, element)) return null;
      for (final Element used in context.elements) {
        (users[used] ??= []).add(element);
      }
      return context;
    }

    for (final LibraryElementImpl library in _libraries) {
      for (final (ElementImpl element, List<ElementImpl> members)
          in _declarationsIn(library)) {
        final MatchContext? context = look(element, null);
        if (context == null) continue;
        for (final member in members) {
          if (look(member, context) == null) continue;
          (users[element] ??= []).add(member);
        }
      }
    }
    final missed = Set<Element>.identity();
    while (changed.isNotEmpty) {
      for (final Element user in users.remove(changed.removeLast()) ?? []) {
        if (declaredItems[user] != null && missed.add(user)) changed.add(user);
      }
    }
    manifestMissedCountForTesting += missed.length;
    return missed;
  }

  /// The library itself and what it declares, each with its members.
  static Iterable<(ElementImpl, List<ElementImpl>)> _declarationsIn(
    LibraryElementImpl library,
  ) sync* {
    yield (library, const []);
    for (final ElementImpl element in library.children.cast()) {
      yield (
        element,
        [
          if (element is InstanceElementImpl) ...[
            ...element.fields,
            ...element.methods,
            ...element.getters,
            ...element.setters,
          ],
          if (element is InterfaceElementImpl) ...element.constructors,
        ],
      );
    }
  }
}

/// How many times [_ManifestBuilder._missed] ran, and how many declarations
/// it removed from `declaredItems`, for tests.
int manifestSecondPassRunsForTesting = 0;
int manifestMissedCountForTesting = 0;

final class _NothingMissed implements Exception {
  const _NothingMissed();
}

/// Calls [_beforeItems] when [LibraryManifestBuilder.computeManifests] has
/// found which declarations keep their items, and builds the others.
final class _BeforeItems extends OperationPerformanceImpl {
  _BeforeItems(this._beforeItems) : super('manifests');

  final void Function() _beforeItems;
  bool _ran = false;

  void checkRan() {
    if (!_ran) {
      throw StateError(
        "LibraryManifestBuilder.computeManifests did not run step 'buildItems'; "
        'update _BeforeItems in bundle_manifests.dart for this analyzer '
        'version.',
      );
    }
  }

  @override
  T run<T>(
    String name,
    T Function(OperationPerformanceImpl performance) operation, {
    Map<String, Object?>? arguments,
  }) {
    if (name == 'buildItems') {
      _ran = true;
      _beforeItems();
    }
    return super.run(name, operation, arguments: arguments);
  }
}

/// What the analyzer stores of a linked library cycle.
typedef _LinkedEntry = ({
  String signature,
  ManifestItemId id,
  Uint8List requirements,
  Map<Uri, LibraryManifestHandle> manifests,
  Uint8List linked,
});

_LinkedEntry _readLinked(Uint8List bytes) {
  final reader = BinaryReader(bytes)..initFromTableTrailer();
  return (
    signature: reader.readStringUtf8(),
    id: ManifestItemId.read(reader),
    requirements: reader.readUint8List(),
    manifests: reader.readMap(
      readKey: reader.readUri,
      readValue: () => LibraryManifestHandle.read(reader),
    ),
    linked: reader.readUint8List(),
  );
}

/// Gives the libraries of a cycle that one of [factories] just linked the
/// manifests [_ManifestBuilder] builds, and returns [now], what the analyzer
/// stores of them, with those: null when its own are right. [was] is what it
/// had stored before, and took the IDs from.
Uint8List? correctLinked(
  Iterable<LinkedElementFactory> factories, {
  required Uint8List was,
  required Uint8List now,
}) {
  final _LinkedEntry entry = _readLinked(now);
  final Map<Uri, LibraryManifestHandle> before = _readLinked(was).manifests;
  if (entry.manifests.entries.every(
    (e) => before[e.key]?.hashForRequirements == e.value.hashForRequirements,
  )) {
    return null;
  }
  final MapEntry(key: Uri first, value: LibraryManifestHandle its) =
      entry.manifests.entries.first;
  final LinkedElementFactory factory = factories.firstWhere(
    (f) =>
        f.libraryManifests[first]?.hashForRequirements ==
        its.hashForRequirements,
  );
  // A reference within the cycle has no ID, as when the analyzer builds them.
  final Map<Uri, LibraryManifestHandle> theirs = {
    for (final Uri uri in entry.manifests.keys)
      uri: factory.libraryManifests.remove(uri)!,
  };
  final Map<Uri, LibraryManifestHandle>? built = _ManifestBuilder(
    factory,
    [for (final Uri uri in theirs.keys) factory.libraryOfUri2(uri)],
    {for (final MapEntry(:key, :value) in before.entries) key: value.instance},
  ).buildIfMissed();
  factory.libraryManifests.addAll(built ?? theirs);
  if (built == null) return null;
  final writer = BinaryWriter()..writeStringUtf8(entry.signature);
  entry.id.write(writer);
  writer
    ..writeUint8List(entry.requirements)
    ..writeMap(
      built,
      writeKey: writer.writeUri,
      writeValue: (manifest) => manifest.write(writer),
    )
    ..writeUint8List(entry.linked)
    ..writeTableTrailer();
  return writer.takeBytes();
}

/// Builds the manifests of libraries read from summary bundles.
///
/// The bundle libraries it does not build have theirs already, and are read
/// as if it had built them too: a reference to one is written without an ID,
/// as within a library cycle. With an ID, a later build of both would take
/// the reference for a changed one.
final class _BundleManifestBuilder extends _ManifestBuilder {
  _BundleManifestBuilder(super.factory, super._libraries, super.inputManifests);

  late final Set<LibraryElement> _built = Set.identity()..addAll(_libraries);

  late final _items = _Items(_built);
  late final _conflicts = _Conflicts(_built);

  @override
  Map<Element, ManifestItem> get declaredItems => _items;

  @override
  Set<Element> get conflictingTopLevelElements => _conflicts;
}

/// The items of the elements being built, and those the manifests of other
/// libraries have for their classes.
final class _Items extends MapBase<Element, ManifestItem> {
  _Items(this._built);

  final Set<LibraryElement> _built;
  final Map<Element, ManifestItem> _items = Map.identity();

  @override
  ManifestItem? operator [](Object? key) {
    final ManifestItem? item = _items[key];
    if (item != null || key is! InterfaceElement) return item;
    final LibraryElement library = key.library;
    if (_built.contains(library)) return null;
    final LibraryManifest? manifest =
        (library as LibraryElementImpl).manifest?.instance;
    final String? name = key.lookupName;
    if (manifest == null || name == null) return null;
    final lookup = LookupName(name);
    return switch (key) {
      ClassElement() => manifest.declaredClasses[lookup],
      EnumElement() => manifest.declaredEnums[lookup],
      ExtensionTypeElement() => manifest.declaredExtensionTypes[lookup],
      MixinElement() => manifest.declaredMixins[lookup],
      _ => null,
    };
  }

  @override
  void operator []=(Element key, ManifestItem value) => _items[key] = value;

  @override
  bool containsKey(Object? key) => _items.containsKey(key);

  @override
  Iterable<Element> get keys => _items.keys;

  @override
  ManifestItem? remove(Object? key) => _items.remove(key);

  @override
  void clear() => _items.clear();
}

/// The conflicting top-level elements of the libraries being built, and
/// those the manifests of the others say conflict.
final class _Conflicts extends SetBase<Element> {
  _Conflicts(this._built);

  final Set<LibraryElement> _built;
  final Set<Element> _elements = {};

  @override
  bool contains(Object? element) {
    if (_elements.contains(element)) return true;
    if (element is! InterfaceElement) return false;
    final LibraryElement library = element.library;
    final String? name = element.lookupName;
    if (name == null || _built.contains(library)) return false;
    final LibraryManifest? manifest =
        (library as LibraryElementImpl).manifest?.instance;
    return manifest?.declaredConflicts.containsKey(LookupName(name)) ?? false;
  }

  @override
  bool add(Element value) => _elements.add(value);

  @override
  Iterator<Element> get iterator => _elements.iterator;

  @override
  int get length => _elements.length;

  @override
  Element? lookup(Object? element) => _elements.lookup(element);

  @override
  bool remove(Object? value) => _elements.remove(value);

  @override
  Set<Element> toSet() => _elements.toSet();
}
