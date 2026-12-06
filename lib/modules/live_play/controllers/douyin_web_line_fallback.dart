import 'dart:async';

import 'package:pure_live/common/index.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:pure_live/core/site/douyin_site.dart';
import 'package:pure_live/modules/live_play/controllers/live_play_controller.dart';

/// 抖音游客取流被降到 720p 时的兜底（做法参照 sunset-L/dart_simple_live_fork）。
///
/// 接口给的档位名是「蓝光」，游客实际拿到的画面却可能只有 720p。这里在最高档起播
/// 2 秒后读解码器的真实分辨率：短边落在 700–740 就解析房间页拿网页版取流地址，
/// 追加为「网页线路」切过去；网页线路起播后分辨率没提高、或 20 秒内没起播，就切回
/// 原线路。只在未登录时启用（登录用户的档位就是真实档位），一个房间在一次使用
/// 里最多尝试一次。
class DouyinWebLineFallback {
  DouyinWebLineFallback(this._live);

  final LivePlayController _live;

  /// 720p 的短边：不同推流端的尺寸略有出入，留出余量。
  static const int _minShortSide = 700;
  static const int _maxShortSide = 740;

  /// 起播后等画面稳定再量分辨率。
  static const Duration _settleDelay = Duration(seconds: 2);
  static const Duration _settleRetryDelay = Duration(seconds: 1);
  static const int _maxSettleRetries = 5;

  /// 切到网页线路后多久没确认就回切。
  static const Duration _confirmTimeout = Duration(seconds: 20);

  static const int _maxRememberedRooms = 50;

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _loadingSub;
  StreamSubscription<int?>? _widthSub;
  StreamSubscription<int?>? _heightSub;
  Timer? _settleTimer;
  Timer? _confirmTimer;

  bool _loading = false;
  int? _width;
  int? _height;

  String? _roomId;

  /// 已追加的网页线路在 playUrls 里的起始下标。
  int? _webLineStart;

  /// 切到网页线路前所在的线路；确认或回切后清空。
  int? _previousLine;
  int _settleRetries = 0;

  /// 本次使用里已经尝试过的房间：网页线路帮不上忙的房间不反复折腾。
  final List<String> _attemptedRooms = [];

  void start() {
    final manager = GlobalPlayerService.instance.playerManager;
    _playingSub = manager.onPlaying.listen(_onPlaying);
    _loadingSub = manager.onLoading.listen((value) => _loading = value);
    _widthSub = manager.width.listen((value) => _width = value);
    _heightSub = manager.height.listen((value) => _height = value);
  }

  void dispose() {
    _settleTimer?.cancel();
    _confirmTimer?.cancel();
    _playingSub?.cancel();
    _loadingSub?.cancel();
    _widthSub?.cancel();
    _heightSub?.cancel();
  }

  /// playUrls 被整体替换（刷新取流地址、换清晰度）后网页线路已不在其中，状态归零。
  void onPlayUrlsChanged(List<String> playUrls) {
    final start = _webLineStart;
    if (start != null && playUrls.length <= start) _clearPending();
  }

  int? get _shortSide {
    final width = _width;
    final height = _height;
    if (width == null || height == null || width <= 0 || height <= 0) return null;
    return width < height ? width : height;
  }

  void _onPlaying(bool playing) {
    if (!playing) return;
    if (_live.currentSite.id != Sites.douyinSite) return;
    // 登录用户的档位就是真实档位，不做猜测。
    if (SettingsService.to.cookieManager.douyinCookie.v.trim().isNotEmpty) return;

    final room = _live.state.value.room.detail;
    final roomId = room?.roomId;
    if (room == null || roomId == null) return;
    if (roomId != _roomId) {
      // 换了房间：上一个房间的画面尺寸与线路状态都不能沿用。
      _roomId = roomId;
      _width = null;
      _height = null;
      _clearPending();
    }

    final player = _live.state.value.player;
    // 只看最高档；轮播回放与纯音频没有可量的画面。
    if (room.isRecord == true || player.currentQuality != 0 || player.qualites.isEmpty) return;
    if (player.isCurrentRoomAudioOnly) return;

    final webStart = _webLineStart;
    final onWebLine = webStart != null && player.currentLineIndex >= webStart;
    if (onWebLine) {
      // 已确认过的网页线路不再复检。
      if (_previousLine != null) _schedule(_settleDelay, () => _confirmWebLine());
    } else if (!_attemptedRooms.contains(roomId)) {
      _schedule(_settleDelay, () => _checkApiLine());
    }
  }

  /// 起播后安排一次检查，到点时线路或地址已经变了就作废。
  void _schedule(Duration delay, VoidCallback action) {
    _settleTimer?.cancel();
    final lineIndex = _live.state.value.player.currentLineIndex;
    final url = _live.state.value.player.playUrlSafe;
    final webStart = _webLineStart;
    _settleTimer = Timer(delay, () {
      _settleTimer = null;
      final player = _live.state.value.player;
      final unchanged =
          player.currentLineIndex == lineIndex && player.playUrlSafe == url && webStart == _webLineStart;
      if (unchanged) action();
    });
  }

  /// 画面还没出来（缓冲中、尺寸未上报）时稍后再量；返回 true 表示已安排重试。
  bool _deferUntilMeasured(VoidCallback retry) {
    final manager = GlobalPlayerService.instance.playerManager;
    if (manager.isPlayingNow && !_loading && _shortSide != null) {
      _settleRetries = 0;
      return false;
    }
    if (_settleRetries++ < _maxSettleRetries) _schedule(_settleRetryDelay, retry);
    return true;
  }

  Future<void> _checkApiLine() async {
    if (_deferUntilMeasured(_checkApiLine)) return;
    final shortSide = _shortSide!;
    if (shortSide < _minShortSide || shortSide > _maxShortSide) return;
    final roomId = _roomId;
    if (roomId == null) return;

    _rememberAttempt(roomId);
    ToastUtil.show(i18n('douyin_web_line_trying'));

    final lineIndex = _live.state.value.player.currentLineIndex;
    final currentUrl = _live.state.value.player.playUrlSafe;

    var webUrls = const <String>[];
    try {
      final site = _live.currentSite.liveSite;
      if (site is DouyinSite) webUrls = await site.getWebPagePlayUrls(roomId);
    } catch (e) {
      // 房间页偶尔是验证码中间页，拿不到就保持当前播放。
      CoreLog.w('douyin web page play urls failed: $e');
    }
    final player = _live.state.value.player;
    // 等网页地址期间用户已经换了线路或清晰度。
    if (player.currentLineIndex != lineIndex || player.playUrlSafe != currentUrl || player.currentQuality != 0) return;
    if (webUrls.isEmpty) {
      ToastUtil.show(i18n('douyin_web_line_unavailable'));
      return;
    }

    final merged = [...player.playUrls, ...webUrls.where((url) => !player.playUrls.contains(url))];
    final target = player.playUrls.length;
    if (target >= merged.length) {
      // 网页地址与当前地址相同。
      ToastUtil.show(i18n('douyin_web_line_unavailable'));
      return;
    }

    _previousLine = lineIndex;
    _webLineStart = target;
    _confirmTimer = Timer(_confirmTimeout, () => unawaited(_rollback()));
    await _switchLine(merged, target);
  }

  Future<void> _confirmWebLine() async {
    if (_deferUntilMeasured(_confirmWebLine)) return;
    if (_shortSide! > _maxShortSide) {
      _confirmTimer?.cancel();
      _previousLine = null;
      ToastUtil.show(i18n('douyin_web_line_confirmed', args: {'size': '$_width×$_height'}));
      return;
    }
    await _rollback();
  }

  Future<void> _rollback() async {
    final previousLine = _previousLine;
    final webStart = _webLineStart;
    if (previousLine == null || webStart == null) return;
    _clearPending();
    ToastUtil.show(i18n('douyin_web_line_rolled_back'));
    final urls = _live.state.value.player.playUrls;
    if (urls.length <= webStart) return;
    await _switchLine(urls.sublist(0, webStart), previousLine);
  }

  /// 不重新取流，直接按新的线路表重建播放器。不能走 setResolution：它会重新取流，
  /// 把刚追加的网页线路冲掉。
  Future<void> _switchLine(List<String> urls, int line) async {
    final roomId = _live.state.value.room.detail?.roomId;
    if (roomId == null) return;
    _width = null;
    _height = null;
    _live.updateRoom(success: false);
    await GlobalPlayerService.instance.playerManager.close();
    await _live.playerController.destroyPlayer();
    _live.updatePlayer(playUrls: urls, currentLineIndex: line);
    await _live.playerController.setPlayer(roomId: roomId);
    _live.updateRoom(success: true);
  }

  void _clearPending() {
    _settleTimer?.cancel();
    _confirmTimer?.cancel();
    _webLineStart = null;
    _previousLine = null;
  }

  void _rememberAttempt(String roomId) {
    _attemptedRooms
      ..remove(roomId)
      ..add(roomId);
    if (_attemptedRooms.length > _maxRememberedRooms) _attemptedRooms.removeAt(0);
  }
}
