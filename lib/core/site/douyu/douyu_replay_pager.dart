import 'package:pure_live/common/models/live_room.dart';

/// 斗鱼「过滤轮播」的分页补偿。
///
/// 列表控制器按固定页长切片消费接口页，并把「不够一页」当成到底。斗鱼接口一页
/// 120 条里常常大半是轮播回放（王者荣耀实测 120 条里 77 条），直接滤掉会让列表
/// 第一页就提前结束、还会跳过几条。这里在中间做一层缓冲：按需多取接口页、滤掉
/// 轮播后凑满固定页长再切片返回；已取过的接口页留在缓冲里，下一页直接复用，
/// 不会重复请求。调用方请求第 1 页即视为开始新一轮（刷新）。
class DouyuReplayPager {
  DouyuReplayPager({required this.pageSize, required this.fetchPage});

  /// 列表控制器要的固定页长。
  final int pageSize;

  /// 取接口原始第 [page] 页（含轮播，房间须带 [LiveRoom.isRecord]）。
  final Future<List<LiveRoom>> Function(int page) fetchPage;

  /// 单次取页最多向后多取多少个接口页（防接口异常时死循环）。
  static const int maxFetchPagesPerCall = 30;

  final List<LiveRoom> _buffer = [];
  final Set<String> _seen = {};

  /// 缓冲区开头对应的全局序号（前面已交付的页已释放）。
  int _dropped = 0;
  int _nextSourcePage = 1;
  int? _sourcePageSize;
  bool _sourceExhausted = false;
  Future<void>? _queue;

  /// 取过滤后的第 [page] 页（固定 [pageSize] 条；不够说明接口已到底）。
  Future<List<LiveRoom>> page(int page) {
    // 同一个列表的请求串行执行，后一页总是在前一页推进完游标后再取。
    final task = (_queue ?? Future<void>.value()).then((_) => _load(page));
    _queue = task.then((_) {}, onError: (_) {});
    return task;
  }

  void _reset() {
    _buffer.clear();
    _seen.clear();
    _dropped = 0;
    _nextSourcePage = 1;
    _sourcePageSize = null;
    _sourceExhausted = false;
  }

  Future<List<LiveRoom>> _load(int page) async {
    if (page <= 1) _reset();
    final start = (page - 1) * pageSize - _dropped;
    if (start < 0) {
      // 调用方回头要前面的页，而缓冲已释放：按新一轮从头取。
      _reset();
      return _load(page);
    }

    var fetched = 0;
    while (!_sourceExhausted && _buffer.length < start + pageSize && fetched < maxFetchPagesPerCall) {
      // 取接口失败时异常直接抛给调用方，游标不动，重试仍从这一接口页开始。
      final raw = await fetchPage(_nextSourcePage);
      fetched++;
      if (raw.isEmpty) {
        _sourceExhausted = true;
        break;
      }
      final sourcePageSize = _sourcePageSize ?? raw.length;
      _sourcePageSize = sourcePageSize;
      _nextSourcePage++;
      for (final room in raw) {
        if (room.isRecord == true) continue;
        if (_seen.add(room.roomId ?? '')) _buffer.add(room);
      }
      // 接口页变短即最后一页（越界返回空页）。
      if (raw.length < sourcePageSize) _sourceExhausted = true;
    }

    if (start >= _buffer.length) return const [];
    final end = (start + pageSize).clamp(0, _buffer.length);
    final result = _buffer.sublist(start, end);
    // 前面的页已交付，释放内存。
    _buffer.removeRange(0, start);
    _dropped += start;
    return result;
  }
}
