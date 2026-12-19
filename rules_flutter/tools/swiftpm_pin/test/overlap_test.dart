import 'package:swiftpm_pin/src/overlap.dart';
import 'package:test/test.dart';

void main() {
  test('sourceKey normalizes git URLs and rejects invalid ones', () {
    for (final url in <String>[
      'https://GitHub.com/Firebase/firebase-ios-sdk.git',
      'http://github.com/firebase/firebase-ios-sdk/',
      'git@github.com:firebase/firebase-ios-sdk.git',
      'ssh://git@github.com/firebase/firebase-ios-sdk',
      'git://github.com/firebase/firebase-ios-sdk.git/',
      'https://github.com/firebase/firebase-ios-sdk.git///',
    ]) {
      expect(
        sourceKey(url),
        'github.com/firebase/firebase-ios-sdk',
        reason: url,
      );
    }
    expect(sourceKey('https://example.com'), isNull);
    expect(sourceKey(null), isNull);
    expect(sourceKey(42), isNull);
  });

  test('every row in knownSdkAliases is valid and catches overlaps', () {
    expect(knownSdkAliases, isNotEmpty);
    for (final MapEntry<String, List<String>> entry
        in knownSdkAliases.entries) {
      final String identity = entry.key;
      final List<String> pods = entry.value;
      expect(identity, equals(identity.toLowerCase()));
      expect(pods, isNotEmpty, reason: identity);
      expect(
        pods,
        equals(<String>[...pods]..sort()),
        reason: '$identity pods should be sorted',
      );
      expect(
        pods.toSet().length,
        pods.length,
        reason: '$identity pods should be unique',
      );

      final Map<String, List<String>> aliases = sdkAliasesFor(<String>[
        identity,
      ]);
      expect(aliases, <String, List<String>>{identity: pods});

      for (final pod in pods) {
        final ({List<String> errors, List<String> unchecked}) httpResult =
            findOverlaps(
              packages: <String, Object?>{
                identity: <String, Object?>{
                  'source': <String, Object?>{
                    'url': 'https://github.com/example/$identity.git',
                  },
                },
              },
              sdkAliases: aliases,
              appleModel: <String, Object?>{
                'pods': <String, Object?>{
                  pod: <String, Object?>{
                    'source': <String, Object?>{
                      'http': 'https://dl.google.com/example/$pod.tar.gz',
                    },
                  },
                },
              },
            );
        expect(
          httpResult.errors,
          hasLength(1),
          reason: '$identity -> $pod (http)',
        );
        expect(httpResult.errors.single, contains('pod `$pod`'));
        expect(httpResult.errors.single, contains('package `$identity`'));
        expect(httpResult.errors.single, contains('sdk_aliases'));
        expect(httpResult.unchecked, isEmpty);

        final ({List<String> errors, List<String> unchecked}) gitMismatch =
            findOverlaps(
              packages: <String, Object?>{
                identity: <String, Object?>{
                  'source': <String, Object?>{
                    'url': 'https://github.com/swiftpm/$identity.git',
                  },
                },
              },
              sdkAliases: aliases,
              appleModel: <String, Object?>{
                'pods': <String, Object?>{
                  pod: <String, Object?>{
                    'source': <String, Object?>{
                      'git': 'https://github.com/cocoapods/$pod.git',
                    },
                  },
                },
              },
            );
        expect(
          gitMismatch.errors,
          hasLength(1),
          reason: '$identity -> $pod (mismatched git URL)',
        );
        expect(gitMismatch.unchecked, isEmpty);
      }
    }
  });

  test('sdkAliasesFor includes only identities present in the model', () {
    expect(sdkAliasesFor(<String>['liba', 'libb']), isEmpty);
    expect(
      sdkAliasesFor(<String>[
        'nanopb',
        'firebase-ios-sdk',
        'abseil-cpp-binary',
      ]),
      <String, List<String>>{
        'abseil-cpp-binary': <String>['abseil'],
        'nanopb': <String>['nanopb'],
      },
    );
  });

  test(
    'findOverlaps reports http/unaliased pods as unchecked and skips path pods',
    () {
      final ({List<String> errors, List<String> unchecked})
      result = findOverlaps(
        packages: <String, Object?>{
          'firebase-ios-sdk': <String, Object?>{
            'source': <String, Object?>{
              'url': 'https://github.com/firebase/firebase-ios-sdk',
            },
          },
        },
        sdkAliases: const <String, List<String>>{},
        appleModel: <String, Object?>{
          'pods': <String, Object?>{
            'Flutter': <String, Object?>{
              'source': <String, Object?>{'path': 'app:ios/Flutter'},
            },
            'Google-Maps-iOS-Utils': <String, Object?>{
              'source': <String, Object?>{
                'git':
                    'https://github.com/googlemaps/google-maps-ios-utils.git',
              },
            },
            'GoogleMaps': <String, Object?>{
              'source': <String, Object?>{
                'http': 'https://dl.google.com/dl/cpdc/GoogleMaps-9.4.0.tar.gz',
              },
            },
            'google_maps_flutter_ios': <String, Object?>{
              'source': <String, Object?>{
                'path': 'pub:hosted/pub.dev/google_maps_flutter_ios-2.18.7/ios',
              },
            },
          },
        },
      );
      expect(result.errors, isEmpty);
      expect(result.unchecked, <String>['GoogleMaps']);
      expect(
        uncheckedOverlapWarning(result.unchecked),
        allOf(
          startsWith('WARNING:'),
          contains('GoogleMaps'),
          contains('best-effort'),
          contains('An SDK must come from exactly one model'),
        ),
      );
      expect(uncheckedOverlapWarning(const <String>[]), isNull);
    },
  );
}
