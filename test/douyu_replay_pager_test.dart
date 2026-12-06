import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/common/models/live_room.dart';
import 'package:pure_live/core/site/douyu/douyu_replay_pager.dart';

/// 接口第 [page] 页：第 1 页 120 条、第 2 页 66 条，每 3 条有 1 条轮播，之后为空页。
List<LiveRoom> _rawPage(int page) {
  if (page > 2) return [];
  final count = page == 1 ? 120 : 66;
  return [
    for (var i = 0; i < count; i++) LiveRoom(roomId: 'r${page}_$i', isRecord: i % 3 == 1),
  ];
}

List<LiveRoom> get _expected => [
  ..._rawPage(1),
  ..._rawPage(2),
].where((room) => room.isRecord != true).toList();

void main() {
  group('DouyuReplayPager', () {
    test('returns every non-replay room in order, in exact pageSize slices', () async {
      final pager = DouyuReplayPager(pageSize: 40, fetchPage: (page) async => _rawPage(page));
      final got = <LiveRoom>[];
      final sizes = <int>[];

      for (var page = 1; page <= 6; page++) {
        final slice = await pager.page(page);
        sizes.add(slice.length);
        got.addAll(slice);
      }

      expect(sizes, [40, 40, 40, 4, 0, 0]);
      expect(got.map((room) => room.roomId), _expected.map((room) => room.roomId));
    });

    test('requesting page 1 starts a new round', () async {
      final fetches = <int>[];
      final pager = DouyuReplayPager(
        pageSize: 40,
        fetchPage: (page) async {
          fetches.add(page);
          return _rawPage(page);
        },
      );

      await pager.page(1);
      await pager.page(2);
      await pager.page(3);
      fetches.clear();
      final first = await pager.page(1);
      final second = await pager.page(2);

      expect(fetches.first, 1);
      expect(first.first.roomId, _expected.first.roomId);
      expect(second.first.roomId, _expected[40].roomId);
    });

    test('re-reads from the start when an earlier page is requested again', () async {
      final pager = DouyuReplayPager(pageSize: 40, fetchPage: (page) async => _rawPage(page));

      await pager.page(1);
      await pager.page(2);
      await pager.page(3);
      final earlier = await pager.page(2);

      expect(earlier.first.roomId, _expected[40].roomId);
      expect(earlier.length, 40);
    });

    test('propagates a fetch error and retries on the same source page', () async {
      final fetches = <int>[];
      var failNext = false;
      final pager = DouyuReplayPager(
        pageSize: 40,
        fetchPage: (page) async {
          fetches.add(page);
          if (page == 2 && failNext) {
            failNext = false;
            throw StateError('boom');
          }
          return _rawPage(page);
        },
      );

      await pager.page(1);
      await pager.page(2);
      failNext = true;
      await expectLater(pager.page(3), throwsStateError);
      final retry = await pager.page(3);

      expect(fetches, [1, 2, 2]);
      expect(retry.first.roomId, _expected[80].roomId);
    });

    test('returns a partial page then empty when the source is shorter than pageSize', () async {
      final pager = DouyuReplayPager(
        pageSize: 40,
        fetchPage: (page) async => [
          for (var i = 0; i < (page == 1 ? 10 : 0); i++) LiveRoom(roomId: 's$i'),
        ],
      );

      expect((await pager.page(1)).length, 10);
      expect(await pager.page(2), isEmpty);
    });

    test('serialises concurrent requests so each caller gets its own page', () async {
      final pager = DouyuReplayPager(pageSize: 40, fetchPage: (page) async => _rawPage(page));
      await pager.page(1);

      final pages = await Future.wait([pager.page(3), pager.page(2), pager.page(4)]);

      expect(pages[0].first.roomId, _expected[80].roomId);
      expect(pages[1].first.roomId, _expected[40].roomId);
      expect(pages[2].map((room) => room.roomId), _expected.skip(120).map((room) => room.roomId));
    });
  });
}
