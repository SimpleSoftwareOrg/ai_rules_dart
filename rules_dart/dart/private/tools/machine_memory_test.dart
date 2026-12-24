// The memory a worker may count on: the machine's, or its control group's.

import 'dart:io';

import 'package:test/test.dart';

import 'machine_memory.dart';

void main() {
  const int mb = 1 << 20;
  const meminfo = 'MemTotal:       16384000 kB\nMemFree:         1000 kB\n';

  int? bytes(Map<String, String> files) =>
      linuxMemoryBytes((path) => files[path]);

  test('this machine says how much it has', () {
    final int? found = machineMemoryBytes();
    expect(found, isNotNull);
    expect(found, greaterThan(256 * mb));
    expect(found, greaterThan(ProcessInfo.currentRss));
    expect(found, lessThan(1 << 50));
  });

  test('is all of it without a limit', () {
    expect(bytes({'/proc/meminfo': meminfo}), 16000 * mb);
    expect(
      bytes({
        '/proc/meminfo': meminfo,
        '/proc/self/cgroup': '0::/user.slice\n',
        '/sys/fs/cgroup/user.slice/memory.max': 'max\n',
      }),
      16000 * mb,
    );
  });

  test('is the least limit of the control group and those above', () {
    Map<String, String> limits(String own, String above, String root) => {
      '/proc/meminfo': meminfo,
      '/proc/self/cgroup': '1:cpu:/x\n0::/a/b:c\n',
      '/sys/fs/cgroup/a/b:c/memory.max': own,
      '/sys/fs/cgroup/a/memory.max': above,
      '/sys/fs/cgroup/memory.max': root,
    };
    expect(bytes(limits('${8 * mb}\n', 'max\n', 'max\n')), 8 * mb);
    expect(bytes(limits('max\n', '${7 * mb}\n', 'max\n')), 7 * mb);
    // What a container sees: its own group is the root.
    expect(bytes(limits('max\n', '${7 * mb}\n', '${6 * mb}\n')), 6 * mb);
  });

  test('knows version 1 of control groups', () {
    expect(
      bytes({
        '/proc/meminfo': meminfo,
        '/proc/self/cgroup': '5:cpu:/x\n4:hugetlb,memory:/docker/1\n',
        '/sys/fs/cgroup/memory/docker/1/memory.limit_in_bytes': '${9 * mb}\n',
        '/sys/fs/cgroup/memory/memory.limit_in_bytes': '9223372036854771712\n',
      }),
      9 * mb,
    );
  });

  test('is unknown without /proc/meminfo', () => expect(bytes({}), isNull));
}
