import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/storage/session_caches.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/alert_detail_page.dart';

void main() {
  tearDown(SnapshotMemory.clear);

  test('a snapshot is fetched once and served from memory the second time', () async {
    var fetches = 0;
    Future<List<int>> fetch() async {
      fetches++;
      return [1, 2, 3];
    }

    final a = await SnapshotMemory.load('v1', fetch);
    final b = await SnapshotMemory.load('v1', fetch);
    expect(a, Uint8List.fromList([1, 2, 3]));
    expect(b, a);
    expect(fetches, 1);
  });

  test('the oldest snapshot is dropped past capacity', () async {
    var fetches = 0;
    Future<List<int>> fetch() async {
      fetches++;
      return [0];
    }

    for (var i = 0; i <= SnapshotMemory.capacity; i++) {
      await SnapshotMemory.load('v$i', fetch);
    }
    await SnapshotMemory.load('v0', fetch);
    expect(fetches, SnapshotMemory.capacity + 2);
  });

  test('a failed fetch is not remembered, and sign-out empties the cache', () async {
    var fetches = 0;
    await expectLater(SnapshotMemory.load('bad', () async {
      fetches++;
      throw Exception('offline');
    }), throwsException);
    await Future<void>.delayed(Duration.zero);
    await SnapshotMemory.load('bad', () async {
      fetches++;
      return [9];
    });
    expect(fetches, 2);
    SessionCaches.register(SnapshotMemory.clear);
    SessionCaches.clearAll();
    await SnapshotMemory.load('bad', () async {
      fetches++;
      return [9];
    });
    expect(fetches, 3);
  });
}
