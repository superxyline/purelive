import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pure_live/common/index.dart';
import 'package:pure_live/modules/live_play/controllers/live_play_controller.dart';
import 'package:pure_live/modules/live_play/controllers/player_state.dart';
import 'package:pure_live/modules/live_play/states/load_type.dart';
import 'package:pure_live/modules/live_play/states/live_play_state.dart';
import 'package:pure_live/modules/live_play/controllers/player_controller.dart';
import 'package:pure_live/modules/live_play/widgets/video_player/video_controller.dart';
import 'package:pure_live/common/services/display_mode_service.dart';
import 'package:qr_flutter/qr_flutter.dart' show QrVersions;

import '../core/tv_back_guard.dart';
import '../core/tv_device_service.dart';
import '../core/tv_settings.dart';
import '../core/tv_theme.dart';
import '../widgets/tv_widgets.dart';

/// TV 播放页（严格对齐 pure_live_TV 播放界面）：
///
/// - 视频恒全屏；顶部信息卡（进房先显示：标题/平台/主播/热度/时钟，自动隐藏）；
/// - 底部控制栏 = 索引模型（OK 呼出，←→ 移动，OK 激活，↑↓ 换台不抢）；
/// - 右侧浮层面板 = 索引选择（播放列表 / 清晰度 / 线路 / 弹幕）；
/// - 键位状态机：无浮层 OK→控制栏、↑↓→换台(300ms 防抖)、←→双击关注、→→播放列表；
///   Back 分级退出：面板 → 控制栏 → 信息卡 → 离开页面。
/// - 换台横幅：切台时顶部显示频道名。
class TvPlayPage extends StatefulWidget {
  const TvPlayPage({
    super.key,
    required this.room,
    required this.rooms,
    this.initialIndex = 0,
  });

  final LiveRoom room;
  final List<LiveRoom> rooms;
  final int initialIndex;

  /// 最近的房间（宿主在页面 pop 后同步网格高亮用）
  static LiveRoom? lastRoom;

  @override
  State<TvPlayPage> createState() => _TvPlayPageState();
}

/// 创建并登记直播页控制器（等价手机端 LivePlayBinding 的手动版）。
/// 失败（TV 进程缺某服务）时抛出，由调用方决定兜底。
void tvEnsureLivePlayController(LiveRoom room) {
  if (Get.isRegistered<LivePlayController>()) {
    Get.delete<LivePlayController>(force: true);
  }
  Get.put(LivePlayController(room: room, site: room.platform ?? ''));
}

/// TV 换台：销毁旧控制器并以新房间重建播放页（pushReplacement，
/// 与手机端"切台=route replace"同策略），避免播放器双实例。
void tvReplacePlayRoute(LiveRoom newRoom, List<LiveRoom> rooms) {
  tvEnsureLivePlayController(newRoom);
  final context = Get.context;
  if (context != null) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => TvPlayPage(room: newRoom, rooms: rooms)),
    );
  }
}

enum _TvZone { none, bar, panel }

enum _TvPanel { playlist, quality, line, danmaku, danmakuList }

class _TvPlayPageState extends State<TvPlayPage> {
  late LiveRoom _currentRoom;
  _TvZone _zone = _TvZone.none;
  _TvPanel _panel = _TvPanel.playlist;
  int _panelIndex = 0;
  int _barIndex = 0;
  bool _showRoomInfo = true;
  bool _showBar = false;
  String _banner = '';
  Timer? _bannerTimer;
  Timer? _infoTimer;
  Timer? _channelTimer;
  int _channelDelta = 0;
  DateTime _lastLeftAt = DateTime.fromMillisecondsSinceEpoch(0);
  /// 返回键防抖：部分电视/遥控器一次物理按压会重复送入 BACK 事件
  /// （goBack+escape 双发，或引擎重复派发），250ms 内的重复事件直接吞掉。
  DateTime _lastBackKeyAt = DateTime.fromMillisecondsSinceEpoch(0);
  /// 菜单键同理：重复触发会让 UI 呼出又立刻收起，用户以为 UI 还开着。
  DateTime _lastMenuKeyAt = DateTime.fromMillisecondsSinceEpoch(0);
  /// UI 空闲计时器：控制栏/面板/信息卡可见时，任何一次按键都会续期，
  /// 15 秒无操作整体收起（对齐手机端全屏控制条自动隐藏）。
  Timer? _uiIdleTimer;
  static const Duration _uiIdleTimeout = Duration(seconds: 15);
  final ScrollController _panelScroll = ScrollController();

  /// 底部控制栏条目索引
  static const int _kPlayPause = 0,
      _kQuality = 1,
      _kLine = 2,
      _kFit = 3,
      _kDanmaku = 4,
      _kDanmakuSetting = 5,
      _kRefresh = 6,
      _kFollow = 7;

  LivePlayController get _ctrl => Get.find<LivePlayController>();
  LivePlayState get _state => _ctrl.state.value;
  VideoController? get _videoController => _state.player.videoController;
  List<BoxFit> get _fitList => SettingsService.to.player.videoFitArray;

  bool get _followed => SettingsService.to.fav.isFavorite(_currentRoom);

  @override
  void initState() {
    super.initState();
    _currentRoom = widget.room;
    TvPlayPage.lastRoom = _currentRoom;
    HardwareKeyboard.instance.addHandler(_globalKeyHandler);
    TvDeviceService.setMenuKeyHandler(_handleMenuKey);
    // 直播流一般只有 60 帧：TV 播放页期间锁定接近 60Hz（60Hz 电视无感，
    // 120Hz 盒子上高刷只会白耗电），退出播放页恢复系统最高刷新率。
    unawaited(DisplayModeService.setHighRefreshRate(false));
    _scheduleInfoHide();
    _scrollPanelToCurrent();
  }

  @override
  void dispose() {
    unawaited(DisplayModeService.setHighRefreshRate(true));
    HardwareKeyboard.instance.removeHandler(_globalKeyHandler);
    TvDeviceService.setMenuKeyHandler(null);
    _bannerTimer?.cancel();
    _infoTimer?.cancel();
    _channelTimer?.cancel();
    _uiIdleTimer?.cancel();
    _panelScroll.dispose();
    // 退出播放页：先显式停掉播放器（声音立即停），再销毁控制器。
    // 换台（pushReplacement）时新控制器已换成新房间，身份不匹配则不删。
    unawaited(GlobalPlayerService.instance.playerManager.stop());
    try {
      if (Get.isRegistered<LivePlayController>()) {
        final ctrl = Get.find<LivePlayController>();
        if (ctrl.room.hasSameIdentity(_currentRoom)) {
          Get.delete<LivePlayController>(force: true);
        }
      }
    } catch (e) {
      debugPrint('[TvPlay] dispose controller error: $e');
    }
    super.dispose();
  }

  void _scheduleInfoHide() {
    _infoTimer?.cancel();
    _infoTimer = Timer(const Duration(seconds: 6), () {
      if (mounted && _showRoomInfo && _zone != _TvZone.none) return;
      if (mounted && _showRoomInfo) setState(() => _showRoomInfo = false);
    });
  }

  // ---------------------------------------------------------------------------
  // UI 空闲自动隐藏（15 秒无操作）
  // ---------------------------------------------------------------------------

  /// 任何一次按键都续期；UI 本来就全隐藏时不挂计时器（避免无谓唤醒）。
  void _touchUi() {
    _uiIdleTimer?.cancel();
    _uiIdleTimer = null;
    if (_zone == _TvZone.none && !_showBar && !_showRoomInfo) return;
    _uiIdleTimer = Timer(_uiIdleTimeout, _hideUiByIdle);
  }

  void _hideUiByIdle() {
    _uiIdleTimer = null;
    if (!mounted) return;
    if (_zone == _TvZone.none && !_showBar && !_showRoomInfo) return;
    setState(() {
      _zone = _TvZone.none;
      _showBar = false;
      _showRoomInfo = false;
    });
  }

  // ---------------------------------------------------------------------------
  // 按键（全局 handler：注册早于播放页内部，必然先收到）
  // ---------------------------------------------------------------------------

  bool _globalKeyHandler(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // 页面正在退出（BACK 已 pop，退出动画期间 State 未 dispose、本 handler
    // 仍注册）：吞掉所有按键。否则此窗口内的 BACK 会再走一次 nav.pop()——
    // 播放页出栈完成后可能把主页也弹掉（"连退两次"），或把退出动画打断。
    final currentRoute = ModalRoute.of(context);
    if (currentRoute != null && !currentRoute.isCurrent) return true;
    final key = event.logicalKey;
    final confirm = key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA;

    try {
      // 任何按键都续期 UI 空闲计时（15 秒无操作自动收起）。
      _touchUi();
      // 菜单键：呼出/退出整个 UI（控制栏+面板）。
      // 与返回键同样存在「一次按压重复送入」的问题：第一次呼出、第二次又收起，
      // 用户以为 UI 还开着，再按返回就退出了——所以要一起防抖。
      if (key == LogicalKeyboardKey.contextMenu) {
        return _handleMenuKey();
      }
      if (confirm) return _onOk();
      if (key == LogicalKeyboardKey.arrowUp) return _onVertical(-1);
      if (key == LogicalKeyboardKey.arrowDown) return _onVertical(1);
      if (key == LogicalKeyboardKey.arrowLeft) return _onLeft();
      if (key == LogicalKeyboardKey.arrowRight) return _onRight();
      if (key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.escape) {
        // 真正的根治：一次物理按压除了按键事件，还会走一条完全独立的
        // 「平台 popRoute」路径（onBackPressed → Navigator.maybePop），
        // 它绕过本页的分级返回直接弹栈——旧代码的 250ms 防抖只挡按键事件，
        // 所以「按一次退两层」一直存在。打标记让全局守卫吞掉那条 popRoute；
        // 页面自己再走 PopScope(canPop:false) 把 popRoute 收敛到同一入口。
        TvBackGuard.markKeyBack();
        return _handleBack();
      }
    } catch (e) {
      debugPrint('[TvPlay] key handler error: $e');
    }
    return false;
  }

  bool _onOk() {
    debugPrint('[TvPlay] onOk zone=$_zone bar=$_barIndex panel=$_panel');
    switch (_zone) {
      case _TvZone.none:
        setState(() {
          _zone = _TvZone.bar;
          _showBar = true;
          _showRoomInfo = false;
          _barIndex = _kPlayPause;
        });
        return true;
      case _TvZone.bar:
        _activateBar();
        return true;
      case _TvZone.panel:
        _activatePanel();
        return true;
    }
  }

  bool _onVertical(int delta) {
    debugPrint('[TvPlay] onVertical $delta zone=$_zone bar=$_barIndex');
    switch (_zone) {
      case _TvZone.none:
      case _TvZone.bar:
        // 无浮层/控制栏：↑↓ 换台（300ms 防抖合并，一次提交）
        _queueChannel(delta);
        return true;
      case _TvZone.panel:
        setState(() {
          _panelIndex = (_panelIndex + delta).clamp(0, _panelLength() - 1);
        });
        _ensurePanelVisible();
        return true;
    }
  }

  bool _onLeft() {
    switch (_zone) {
      case _TvZone.none:
        // 双击关注/取关（500ms 双击窗），单击提示
        final now = DateTime.now();
        if (now.difference(_lastLeftAt) <= const Duration(milliseconds: 500)) {
          _lastLeftAt = DateTime.fromMillisecondsSinceEpoch(0);
          _toggleFollow();
        } else {
          _lastLeftAt = now;
          _showBanner(_followed ? '再按一次← 取消关注' : '再按一次← 关注主播');
        }
        return true;
      case _TvZone.bar:
        setState(() {
          _barIndex = (_barIndex - 1).clamp(0, _kFollow);
        });
        return true;
      case _TvZone.panel:
        if (_shiftPanel(-1)) return true;
        _closePanel();
        return true;
    }
  }

  bool _onRight() {
    switch (_zone) {
      case _TvZone.none:
        _openPanel(_TvPanel.playlist);
        return true;
      case _TvZone.bar:
        setState(() {
          _barIndex = (_barIndex + 1).clamp(0, _kFollow);
        });
        return true;
      case _TvZone.panel:
        if (_shiftPanel(1)) return true;
        _closePanel();
        return true;
    }
  }

  /// 菜单键：UI 可见→整体隐藏；隐藏→呼出控制栏
  void _toggleUi() {
    setState(() {
      if (_zone == _TvZone.none && !_showBar) {
        _zone = _TvZone.bar;
        _showBar = true;
        _showRoomInfo = false;
        _barIndex = _kPlayPause;
      } else {
        _zone = _TvZone.none;
        _showBar = false;
      }
    });
  }

  /// 菜单键统一入口：两条路径共用——① Flutter 键映射（`contextMenu`）；
  /// ② 原生 `MainActivity.onKeyDown` 直达通道（`TvDeviceService.setMenuKeyHandler`）。
  ///
  /// 两条路径可能对同一次物理按压都命中（部分遥控器 KEYCODE_MENU 既被 Flutter
  /// 映射成 contextMenu，原生 onKeyDown 又转发一次），不去重的话第一次呼出 UI、
  /// 第二次立刻收起，用户会以为菜单键失灵。所以这里统一 250ms 去重。
  bool _handleMenuKey() {
    if (!mounted) return true;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return true;
    final now = DateTime.now();
    if (now.difference(_lastMenuKeyAt) < const Duration(milliseconds: 250)) return true;
    _lastMenuKeyAt = now;
    _touchUi();
    _toggleUi();
    return true;
  }

  /// 返回键统一入口：按键事件（Focus/HardwareKeyboard）与平台 popRoute
  /// （PopScope.onPopInvoked）两条路径共用，250ms 内的重复调用视为同一次按压。
  /// 部分遥控器一次按压会重复送入 BACK（goBack + escape 双发 / 引擎重复派发），
  /// 不去重的话第一次收 UI、第二次就把页面 pop 掉了。
  bool _handleBack() {
    final now = DateTime.now();
    if (now.difference(_lastBackKeyAt) < const Duration(milliseconds: 250)) return true;
    _lastBackKeyAt = now;
    return _onBack();
  }

  bool _onBack() {
    switch (_zone) {
      case _TvZone.panel:
      case _TvZone.bar:
        // UI 可见时返回 = 先退出整个 UI
        setState(() {
          _zone = _TvZone.none;
          _showBar = false;
        });
        return true;
      case _TvZone.none:
        if (_showRoomInfo) {
          setState(() => _showRoomInfo = false);
          return true;
        }
        final nav = Navigator.of(context);
        if (nav.canPop()) nav.pop();
        return true;
    }
  }

  // ---------------------------------------------------------------------------
  // 控制栏动作
  // ---------------------------------------------------------------------------

  void _activateBar() {
    debugPrint('[TvPlay] activateBar $_barIndex');
    switch (_barIndex) {
      case _kPlayPause:
        GlobalPlayerService.instance.playerManager.togglePlayPause(source: 'tv.remote.ok');
        if (mounted) setState(() {});
        break;
      case _kQuality:
        _openPanel(_TvPanel.quality);
        break;
      case _kLine:
        _openPanel(_TvPanel.line);
        break;
      case _kFit:
        final manager = GlobalPlayerService.instance.playerManager;
        manager.changeVideoFit((manager.videoFitIndex.value + 1) % _fitList.length);
        _showBanner('画面比例：${_fitName(manager.videoFitIndex.value)}');
        if (mounted) setState(() {});
        break;
      case _kDanmaku:
        final dm = SettingsService.to.danmaku;
        final next = !dm.enableDanmakuDisplay.v;
        dm.enableDanmakuDisplay.v = next;
        _showBanner(next ? '弹幕已开启' : '弹幕已关闭');
        if (next) _ensureDanmakuConnected();
        if (mounted) setState(() {});
        break;
      case _kDanmakuSetting:
        _openPanel(_TvPanel.danmaku);
        break;
      case _kRefresh:
        _videoController?.refresh();
        _showBanner('刷新播放');
        break;
      case _kFollow:
        _toggleFollow();
        break;
    }
  }

  String _fitName(int index) {
    final names = ['contain', 'fill', 'cover', '16:9', '4:3'];
    return index >= 0 && index < names.length ? names[index] : '$index';
  }

  /// 打开弹幕开关后确保弹幕连接真的建立。
  ///
  /// 进房时开关是关的话，LivePlayController 只在 enablePipDanmaku 也为真时
  /// 才连弹幕；只翻开关本身不保证补连（设置项的 everAll worker 会补，但依赖
  /// 房间详情已就绪）。这里显式兜一次，幂等——已连接时 connectRoom 直接返回。
  void _ensureDanmakuConnected() {
    final detail = _state.room.detail;
    if (detail == null) return;
    unawaited(_ctrl.danmakuController.connectRoom(detail));
  }

  void _toggleFollow() {
    final fav = SettingsService.to.fav;
    if (fav.isFavorite(_currentRoom)) {
      fav.removeRoom(_currentRoom);
      _showBanner('已取消关注 ${_currentRoom.nick ?? ''}');
    } else {
      fav.addRoom(_currentRoom);
      _showBanner('已关注 ${_currentRoom.nick ?? ''}');
    }
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------------------
  // 面板
  // ---------------------------------------------------------------------------

  int _panelLength() {
    switch (_panel) {
      case _TvPanel.playlist:
        return widget.rooms.isEmpty ? 1 : widget.rooms.length;
      case _TvPanel.quality:
        return (_state.player.qualites.isEmpty ? 1 : _state.player.qualites.length);
      case _TvPanel.line:
        return (_state.player.playUrls.isEmpty ? 1 : _state.player.playUrls.length);
      case _TvPanel.danmaku:
        return _danmakuRows().length;
      case _TvPanel.danmakuList:
        return 1;
    }
  }

  void _openPanel(_TvPanel kind) {
    debugPrint('[TvPlay] openPanel $kind');
    setState(() {
      _panel = kind;
      _zone = _TvZone.panel;
      _showBar = false;
      _panelIndex = _initialPanelIndex(kind).clamp(0, _panelLength() - 1);
    });
    _scrollPanelToCurrent();
  }

  int _initialPanelIndex(_TvPanel kind) {
    switch (kind) {
      case _TvPanel.playlist:
        return widget.rooms.indexWhere((r) => r.hasSameIdentity(_currentRoom));
      case _TvPanel.quality:
        return _state.player.currentQuality;
      case _TvPanel.line:
        return _state.player.currentLineIndex;
      case _TvPanel.danmaku:
      case _TvPanel.danmakuList:
        return 0;
    }
  }

  void _closePanel() {
    setState(() {
      _zone = _TvZone.bar;
      _showBar = true;
    });
  }

  void _activatePanel() {
    switch (_panel) {
      case _TvPanel.playlist:
        final rooms = widget.rooms;
        if (rooms.isEmpty || _panelIndex >= rooms.length) return;
        final target = rooms[_panelIndex];
        if (target.hasSameIdentity(_currentRoom)) return;
        _switchToRoom(target);
        break;
      case _TvPanel.quality:
        final qualities = _state.player.qualites;
        if (qualities.isEmpty || _panelIndex >= qualities.length) return;
        _ctrl.setResolution(ReloadDataType.refreash, _panelIndex, _state.player.currentLineIndex);
        _showBanner('清晰度：${qualities[_panelIndex].quality}');
        _closePanel();
        break;
      case _TvPanel.line:
        final lines = _state.player.playUrls;
        if (lines.isEmpty || _panelIndex >= lines.length) return;
        _ctrl.setResolution(ReloadDataType.changeLine, _state.player.currentQuality, _panelIndex);
        _showBanner('线路 ${_panelIndex + 1}');
        _closePanel();
        break;
      case _TvPanel.danmaku:
        final rows = _danmakuRows();
        if (_panelIndex < 0 || _panelIndex >= rows.length) return;
        rows[_panelIndex].onOk?.call();
        if (mounted) setState(() {});
        break;
      case _TvPanel.danmakuList:
        // 列表页只读，OK 回到弹幕设置
        _openPanel(_TvPanel.danmaku);
        break;
    }
  }

  /// 面板内的 ←/→：弹幕设置面板用它步进（字号/速度/透明度/区域/颜色），
  /// 其余面板保持「左右键 = 关闭面板」。
  bool _shiftPanel(int direction) {
    if (_panel != _TvPanel.danmaku) return false;
    final rows = _danmakuRows();
    if (_panelIndex < 0 || _panelIndex >= rows.length) return false;
    final shift = rows[_panelIndex].onShift;
    if (shift == null) return false;
    shift(direction);
    if (mounted) setState(() {});
    return true;
  }

  void _ensurePanelVisible() {
    if (!_panelScroll.hasClients) return;
    const rowH = 64.0;
    final viewport = _panelScroll.position.viewportDimension;
    final target = _panelIndex * rowH;
    final max = _panelScroll.position.maxScrollExtent;
    if (target < _panelScroll.offset) {
      _panelScroll.animateTo((target - rowH).clamp(0.0, max),
          duration: TvTheme.pageTransitionDuration, curve: TvTheme.focusCurve);
    } else if (target + rowH > _panelScroll.offset + viewport) {
      _panelScroll.animateTo((target + rowH - viewport).clamp(0.0, max),
          duration: TvTheme.pageTransitionDuration, curve: TvTheme.focusCurve);
    }
  }

  void _scrollPanelToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensurePanelVisible());
  }

  // ---------------------------------------------------------------------------
  // 换台（300ms 防抖 + 横幅）
  // ---------------------------------------------------------------------------

  void _queueChannel(int delta) {
    _channelDelta += delta;
    _channelTimer?.cancel();
    _channelTimer = Timer(const Duration(milliseconds: 300), () {
      final d = _channelDelta;
      _channelDelta = 0;
      if (d != 0) _switchChannel(d);
    });
  }

  void _switchChannel(int delta) {
    final rooms = widget.rooms;
    if (rooms.isEmpty) return;
    var idx = rooms.indexWhere((r) => r.hasSameIdentity(_currentRoom));
    idx = (idx + delta) % rooms.length;
    final target = rooms[idx < 0 ? idx + rooms.length : idx];
    if (target.hasSameIdentity(_currentRoom)) return;
    _switchToRoom(target);
  }

  void _switchToRoom(LiveRoom target) {
    _currentRoom = target;
    TvPlayPage.lastRoom = target;
    tvReplacePlayRoute(target, widget.rooms);
    _showBanner('${target.nick?.isNotEmpty == true ? target.nick : target.roomId}');
    _panelIndex = _initialPanelIndex(_panel).clamp(0, _panelLength() - 1);
    _scrollPanelToCurrent();
    if (mounted) setState(() {});
  }

  void _showBanner(String text) {
    setState(() => _banner = text);
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _banner = '');
    });
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final manager = GlobalPlayerService.instance.playerManager;
    // 键位处理只走全局 HardwareKeyboard handler（唯一入口）：
    // 若 Focus.onKeyEvent 也路由到 _globalKeyHandler，一次按键会触发两次
    // （全局 + 焦点链），表现为"索引跳两格/面板开了又关"。
    //
    // PopScope(canPop:false)：一次物理按压除了按键事件还会产生一条独立的
    // 平台 popRoute，它会绕过本页的分级返回直接把播放页弹掉。这里把它收敛到
    // 与按键同一条 _handleBack() 入口（内含 250ms 去重），全局 TvBackGuard
    // 再吞掉已经被按键路径处理过的那一次。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _handleBack();
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // 全屏视频（含音频模式 UI）
              ValueListenableBuilder<int>(
                valueListenable: manager.videoFitIndex,
                builder: (context, fitIndex, _) => manager.getVideoWidget(fitIndex, fitList: _fitList),
              ),
              // TV 弹幕飘屏（顶部 1/3 区域滚动）
              const Positioned.fill(child: _TvDanmakuOverlay()),
              // 顶部信息卡
              if (_showRoomInfo) _buildInfoCard(context),
              // 换台横幅
              if (_banner.isNotEmpty)
                Positioned(
                  top: context.tvDp(20),
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: context.tvDp(18), vertical: context.tvDp(8)),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(context.tvDp(999)),
                        border: Border.all(color: TvTheme.focusColor.withValues(alpha: 0.5)),
                      ),
                      child: Text(_banner, style: TextStyle(fontSize: context.tvSp(16), color: Colors.white)),
                    ),
                  ),
                ),
              // 右侧浮层面板
              if (_zone == _TvZone.panel) _buildPanel(context),
              // 底部控制栏
              if (_showBar) _buildControlBar(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfoCard(BuildContext context) {
    final detail = _state.room.detail;
    final title = detail?.title?.isNotEmpty == true ? detail!.title! : (_currentRoom.title ?? '');
    final nick = detail?.nick?.isNotEmpty == true ? detail!.nick! : (_currentRoom.nick ?? '');
    final platform = (_currentRoom.platform ?? '').toUpperCase();
    final heat = (detail?.watching?.isNotEmpty == true)
        ? detail!.watching!
        : (detail?.popularity?.isNotEmpty == true ? detail!.popularity! : '');
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(context.tvDp(20), context.tvDp(12), context.tvDp(20), context.tvDp(10)),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent]),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: context.tvSp(20), fontWeight: FontWeight.w700, color: Colors.white)),
                  SizedBox(height: context.tvDp(4)),
                  Text('$platform · $nick${heat.isEmpty ? '' : ' · 热度 $heat'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: context.tvSp(14), color: Colors.white70)),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${two(now.hour)}:${two(now.minute)}',
                    style: TextStyle(
                        fontSize: context.tvSp(20), fontWeight: FontWeight.w700, color: Colors.white)),
                SizedBox(height: context.tvDp(2)),
                Text('$_followedText',
                    style: TextStyle(fontSize: context.tvSp(12), color: Colors.white70)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String get _followedText => _followed ? '已关注 · 按←双击取消' : '未关注 · 按←双击关注';

  Widget _buildControlBar(BuildContext context) {
    final items = <(IconData, String)>[
      (Icons.play_circle_fill_rounded, '播放/暂停'),
      (Icons.high_quality_rounded, '清晰度'),
      (Icons.alt_route_rounded, '线路'),
      (Icons.aspect_ratio_rounded, '画面比例'),
      (Icons.subtitles_rounded, SettingsService.to.danmaku.enableDanmakuDisplay.v ? '弹幕：开' : '弹幕：关'),
      (Icons.tune_rounded, '弹幕设置'),
      (Icons.refresh_rounded, '刷新'),
      (Icons.favorite_rounded, _followed ? '取消关注' : '关注'),
    ];
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(context.tvDp(16), context.tvDp(8), context.tvDp(16), context.tvDp(12)),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Colors.black87, Colors.transparent]),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (var i = 0; i < items.length; i++)
              _BarItem(
                icon: items[i].$1,
                label: items[i].$2,
                active: _zone == _TvZone.bar && _barIndex == i,
                onTap: () {
                  setState(() {
                    _zone = _TvZone.bar;
                    _showBar = true;
                    _barIndex = i;
                  });
                  _activateBar();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPanel(BuildContext context) {
    final title = switch (_panel) {
      _TvPanel.playlist => '播放列表',
      _TvPanel.quality => '清晰度',
      _TvPanel.line => '线路',
      _TvPanel.danmaku => '弹幕设置',
      _TvPanel.danmakuList => '弹幕列表',
    };
    return Positioned(
      top: context.tvDp(12),
      right: context.tvDp(12),
      bottom: context.tvDp(12),
      width: context.tvDp(400),
      child: Container(
        padding: EdgeInsets.all(context.tvDp(12)),
        decoration: BoxDecoration(
          color: TvTheme.background.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(context.tvDp(TvTheme.panelRadius)),
          border: Border.all(color: TvTheme.focusColor.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: context.tvDp(6), vertical: context.tvDp(4)),
              child: Text(title,
                  style: TextStyle(
                      fontSize: context.tvSp(18), fontWeight: FontWeight.w700, color: TvTheme.textPrimary)),
            ),
            SizedBox(height: context.tvDp(6)),
            Expanded(child: _buildPanelBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildPanelBody(BuildContext context) {
    switch (_panel) {
      case _TvPanel.playlist:
        return _buildPlaylist(context);
      case _TvPanel.quality:
        return _buildQualityList(context);
      case _TvPanel.line:
        return _buildLineList(context);
      case _TvPanel.danmaku:
        return _buildDanmakuSettings(context);
      case _TvPanel.danmakuList:
        return _buildDanmakuList(context);
    }
  }

  Widget _panelRow({
    required bool active,
    required String label,
    String? subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: EdgeInsets.only(bottom: context.tvDp(4)),
        padding: EdgeInsets.symmetric(horizontal: context.tvDp(12), vertical: context.tvDp(12)),
        decoration: BoxDecoration(
          color: active ? TvTheme.focusColor : TvTheme.subtleFill,
          borderRadius: BorderRadius.circular(context.tvDp(10)),
          border: active ? Border.all(color: Colors.white70) : null,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: context.tvSp(15),
                          fontWeight: FontWeight.w600,
                          color: active ? Colors.white : TvTheme.textPrimary)),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: context.tvSp(12),
                            color: active ? Colors.white70 : TvTheme.textSecondary)),
                ],
              ),
            ),
            if (trailing != null) trailing,
          ],
        ),
      ),
    );
  }

  Widget _buildPlaylist(BuildContext context) {
    final rooms = widget.rooms;
    if (rooms.isEmpty) return TvEmpty(message: '暂无房间');
    return ListView.builder(
      controller: _panelScroll,
      itemCount: rooms.length,
      itemBuilder: (context, index) {
        final room = rooms[index];
        final active = index == _panelIndex;
        final live = room.liveStatus == LiveStatus.live && room.status == true;
        return _panelRow(
          active: active,
          label: room.nick?.isNotEmpty == true ? room.nick! : (room.roomId ?? ''),
          subtitle: '${(room.platform ?? '').toUpperCase()}${live ? " · 直播中" : ""}',
          onTap: () {
            setState(() => _panelIndex = index);
            _activatePanel();
          },
          trailing: live
              ? Icon(Icons.circle, size: context.tvDp(10), color: Colors.redAccent)
              : null,
        );
      },
    );
  }

  Widget _buildQualityList(BuildContext context) {
    final qualities = _state.player.qualites;
    if (qualities.isEmpty) return TvEmpty(message: '清晰度加载中...');
    return ListView.builder(
      controller: _panelScroll,
      itemCount: qualities.length,
      itemBuilder: (context, index) {
        final active = index == _panelIndex;
        final current = index == _state.player.currentQuality;
        return _panelRow(
          active: active,
          label: qualities[index].quality,
          subtitle: current ? '当前' : null,
          onTap: () {
            setState(() => _panelIndex = index);
            _activatePanel();
          },
          trailing: current
              ? Icon(Icons.check_rounded, size: context.tvDp(18), color: TvTheme.focusColor)
              : null,
        );
      },
    );
  }

  Widget _buildLineList(BuildContext context) {
    final lines = _state.player.playUrls;
    if (lines.isEmpty) return TvEmpty(message: '线路加载中...');
    return ListView.builder(
      controller: _panelScroll,
      itemCount: lines.length,
      itemBuilder: (context, index) {
        final active = index == _panelIndex;
        final current = index == _state.player.currentLineIndex;
        return _panelRow(
          active: active,
          label: '线路 ${index + 1}',
          subtitle: current ? '当前' : null,
          onTap: () {
            setState(() => _panelIndex = index);
            _activatePanel();
          },
          trailing: current
              ? Icon(Icons.check_rounded, size: context.tvDp(18), color: TvTheme.focusColor)
              : null,
        );
      },
    );
  }

  /// 弹幕设置面板的行模型。↑↓ 移动，OK 切换/下一档，←→ 步进。
  /// 与 TV 设置页的弹幕分组同源（同一批 SettingsService 键），只是搬进直播间，
  /// 免得调个弹幕速度还要退回设置页。
  List<_TvDanmakuRow> _danmakuRows() {
    final dm = SettingsService.to.danmaku;
    const sizes = [14.0, 16.0, 18.0, 20.0, 22.0, 26.0, 30.0];
    const speeds = [40.0, 80.0, 120.0, 180.0, 240.0, 320.0];
    const speedNames = ['很慢', '慢', '正常', '快', '很快', '极快'];
    const opacities = [0.3, 0.5, 0.7, 0.85, 1.0];
    const areas = [0.25, 0.5, 0.75, 1.0];

    void step(void Function(double) apply, double current, List<double> values, int direction) {
      final i = values.indexOf(current);
      apply(values[((i < 0 ? 0 : i) + direction + values.length) % values.length]);
    }

    return [
      _TvDanmakuRow(
        label: '显示弹幕',
        value: () => dm.enableDanmakuDisplay.v ? '开' : '关',
        onOk: () {
          final next = !dm.enableDanmakuDisplay.v;
          dm.enableDanmakuDisplay.v = next;
          if (next) _ensureDanmakuConnected();
        },
      ),
      _TvDanmakuRow(
        label: '弹幕字号',
        value: () => dm.danmakuFontSize.v.toStringAsFixed(0),
        onShift: (d) => step((v) => dm.danmakuFontSize.v = v, dm.danmakuFontSize.v, sizes, d),
        onOk: () => step((v) => dm.danmakuFontSize.v = v, dm.danmakuFontSize.v, sizes, 1),
      ),
      _TvDanmakuRow(
        label: '弹幕速度',
        value: () {
          final i = speeds.indexOf(dm.danmakuSpeed.v);
          return i >= 0 ? speedNames[i] : dm.danmakuSpeed.v.toStringAsFixed(0);
        },
        onShift: (d) => step((v) => dm.danmakuSpeed.v = v, dm.danmakuSpeed.v, speeds, d),
        onOk: () => step((v) => dm.danmakuSpeed.v = v, dm.danmakuSpeed.v, speeds, 1),
      ),
      _TvDanmakuRow(
        label: '不透明度',
        value: () => '${(dm.danmakuOpacity.v * 100).toStringAsFixed(0)}%',
        onShift: (d) => step((v) => dm.danmakuOpacity.v = v, dm.danmakuOpacity.v, opacities, d),
        onOk: () => step((v) => dm.danmakuOpacity.v = v, dm.danmakuOpacity.v, opacities, 1),
      ),
      _TvDanmakuRow(
        label: '显示区域',
        value: () => '${(dm.danmakuArea.v * 100).toStringAsFixed(0)}%',
        onShift: (d) => step((v) => dm.danmakuArea.v = v, dm.danmakuArea.v, areas, d),
        onOk: () => step((v) => dm.danmakuArea.v = v, dm.danmakuArea.v, areas, 1),
      ),
      _TvDanmakuRow(
        label: '弹幕颜色',
        value: () => TvSettings.danmakuColorMode.v == 0 ? '平台原色' : '纯白',
        onShift: (d) => TvSettings.danmakuColorMode.v = (TvSettings.danmakuColorMode.v + d) % 2,
        onOk: () => TvSettings.danmakuColorMode.v = TvSettings.danmakuColorMode.v == 0 ? 1 : 0,
      ),
      _TvDanmakuRow(
        label: '查看弹幕列表',
        value: () => 'OK 进入',
        onOk: () => _openPanel(_TvPanel.danmakuList),
      ),
    ];
  }

  Widget _buildDanmakuSettings(BuildContext context) {
    final rows = _danmakuRows();
    return ListView.builder(
      controller: _panelScroll,
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        final active = index == _panelIndex;
        return _panelRow(
          active: active,
          label: row.label,
          subtitle: row.onShift != null ? '←→ 调整 · OK 下一档' : null,
          onTap: () {
            setState(() => _panelIndex = index);
            _activatePanel();
          },
          trailing: Text(
            row.value(),
            style: TextStyle(
              fontSize: context.tvSp(14),
              fontWeight: FontWeight.w600,
              color: active ? Colors.white : TvTheme.focusColor,
            ),
          ),
        );
      },
    );
  }

  Widget _buildDanmakuList(BuildContext context) {
    return Obx(() {
      final messages = _ctrl.danmakuMessages;
      final chat = messages.where((m) => m.type == LiveMessageType.chat).toList();
      if (chat.isEmpty) return TvEmpty(message: '暂无弹幕');
      return ListView.builder(
        controller: _panelScroll,
        itemCount: chat.length,
        itemBuilder: (context, index) {
          final m = chat[chat.length - 1 - index];
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: context.tvDp(6), vertical: context.tvDp(5)),
            child: RichText(
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              text: TextSpan(
                style: TextStyle(fontSize: context.tvSp(13), height: 1.4),
                children: [
                  TextSpan(text: '${m.userName}：', style: TextStyle(color: TvTheme.focusColor)),
                  TextSpan(text: m.message, style: TextStyle(color: TvTheme.textPrimary)),
                ],
              ),
            ),
          );
        },
      );
    });
  }
}

/// 底部控制栏条目
class _BarItem extends StatelessWidget {
  const _BarItem({required this.icon, required this.label, required this.active, this.onTap});

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: TvTheme.focusDuration,
        curve: TvTheme.focusCurve,
        padding: EdgeInsets.symmetric(horizontal: context.tvDp(14), vertical: context.tvDp(8)),
        decoration: BoxDecoration(
          color: active ? TvTheme.focusColor : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(context.tvDp(12)),
          border: Border.all(color: active ? Colors.white70 : Colors.transparent),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: context.tvDp(22), color: active ? Colors.white : Colors.white70),
            SizedBox(height: context.tvDp(3)),
            Text(label, style: TextStyle(fontSize: context.tvSp(12), color: Colors.white)),
          ],
        ),
      ),
    );
  }
}


/// 弹幕设置面板行（索引模型：↑↓ 移动，OK 切换/下一档，←→ 步进）
class _TvDanmakuRow {
  final String label;
  final String Function() value;
  final VoidCallback? onOk;
  final void Function(int direction)? onShift;

  const _TvDanmakuRow({required this.label, required this.value, this.onOk, this.onShift});
}

/// TV 弹幕飘屏：多车道横向滚动，铺满「显示区域」设定的高度。
///
/// 消息源 = LivePlayController.danmakuMessages（仅聊天类型）；
/// 受「显示弹幕」开关控制；字号 / 速度 / 不透明度 / 区域与手机端共用同一批
/// 设置键；颜色默认用平台原色（与手机端一致），可在弹幕设置面板改成纯白。
class _TvDanmakuOverlay extends StatefulWidget {
  const _TvDanmakuOverlay();

  @override
  State<_TvDanmakuOverlay> createState() => _TvDanmakuOverlayState();
}

class _FlyingDanmaku {
  LiveMessage message = LiveMessage(
      type: LiveMessageType.chat, userName: '', message: '', color: LiveMessageColor.white);
  int lane = 0;
  double t = 0; // 0=右缘外 1=完全离开左缘
  double width = 0;
  /// 测量宽度时用的字号；字号设置变了要重新量，否则左右位置会错位。
  double measuredFontSize = -1;
}

class _TvDanmakuOverlayState extends State<_TvDanmakuOverlay> {
  final List<_FlyingDanmaku> _flying = [];
  /// 已消费到的最后一条消息（按对象身份追踪，不用长度差——见 _resolveNewStart）。
  LiveMessage? _lastTail;
  Timer? _ticker;
  Worker? _msgWorker;
  // 动态车道：车道数随字号与可用高度自适应
  int _laneCount = 6;
  double _laneH = 24;
  // 每车道最新一条弹幕（防重叠选道用）
  final List<_FlyingDanmaku?> _lastInLane = [];
  static const Duration _tick = Duration(milliseconds: 33);
  /// 回溯寻找上次消费位置的上限。danmakuMessages 封顶 500 条，
  /// 正常一个批次（32ms）远到不了这个量级。
  static const int _maxBacktrack = 200;

  LivePlayController get _ctrl => Get.find<LivePlayController>();

  @override
  void initState() {
    super.initState();
    final messages = _ctrl.danmakuMessages;
    _lastTail = messages.isEmpty ? null : messages.last;
    // 消息监听只注册一次（不能放 build 里，否则每次重建叠加 worker）
    _msgWorker = ever(_ctrl.danmakuMessages, (_) => _onMessages());
    // ticker 按需启动：没有飞行中的弹幕时不跑（空闲时每秒 30 次的
    // 定时唤醒是 TV 播放页全程的纯耗电），首条弹幕入队才启动
  }

  void _startTicker() {
    _ticker ??= Timer.periodic(_tick, (_) => _tickStep());
  }

  void _stopTickerIfIdle() {
    if (_flying.isNotEmpty) return;
    _ticker?.cancel();
    _ticker = null;
  }

  double get _fontSize {
    return context.tvSp(SettingsService.to.danmaku.danmakuFontSize.v);
  }

  /// 用 TextPainter 精确测量一条弹幕的实际宽度（估算在 emoji / 宽字符下偏差大）。
  /// TV 端弹幕只显示正文，不带昵称。
  double _measureWidth(LiveMessage m, double fontSize) {
    final painter = TextPainter(
      text: TextSpan(text: m.message, style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
    )..layout();
    return painter.width;
  }

  double _itemWidth(_FlyingDanmaku item, double fontSize) {
    if (item.measuredFontSize != fontSize || item.width <= 0) {
      item.width = _measureWidth(item.message, fontSize);
      item.measuredFontSize = fontSize;
    }
    return item.width;
  }

  /// 防重叠选道：优先选「车道尾右缘已完全让出新弹幕宽度」的车道（零重叠）；
  /// 全忙时选尾部进度最快（左缘最小、最早离开）的车道。
  int _pickLane(double estWidth, double w) {
    if (_lastInLane.length != _laneCount) {
      _lastInLane
        ..clear()
        ..length = _laneCount;
    }
    int? free;
    var freeRight = double.infinity;
    int? busy;
    var busyLeft = double.infinity;
    for (var lane = 0; lane < _laneCount; lane++) {
      final last = _lastInLane[lane];
      if (last == null || last.t >= 1.0) {
        _lastInLane[lane] = null;
        return lane; // 空车道
      }
      final lastLeft = w - last.t * (w + last.width);
      final lastRight = lastLeft + last.width;
      if (lastRight <= w - estWidth && lastRight < freeRight) {
        free = lane;
        freeRight = lastRight;
      }
      if (lastLeft < busyLeft) {
        busy = lane;
        busyLeft = lastLeft;
      }
    }
    return free ?? busy ?? 0;
  }

  void _tickStep() {
    if (!mounted) return;
    if (_flying.isEmpty) {
      _stopTickerIfIdle();
      return;
    }
    final speed = SettingsService.to.danmaku.danmakuSpeed.v.clamp(20, 400).toDouble() * 3;
    final w = MediaQuery.sizeOf(context).width;
    final fontSize = _fontSize;
    final dt = _tick.inMilliseconds / 1000.0;
    for (final item in _flying) {
      item.t += (speed * dt) / (w + _itemWidth(item, fontSize));
    }
    _flying.removeWhere((item) => item.t >= 1.0);
    // 全部飞完：停掉 ticker（最后一条在移除前一帧已滚出屏外左缘，无需再绘制）
    _stopTickerIfIdle();
    if (mounted && _flying.isNotEmpty) setState(() {});
  }

  /// 新消息的起始下标。
  ///
  /// 必须按对象身份回溯，不能用「长度差」：`LivePlayController` 把历史封顶在
  /// 500 条（_maxDanmakuHistory），封顶后列表长度不再增长，长度差恒为 0——
  /// 弹幕会永久停更。表现为「进房间时弹幕是关的，消息在后台攒满 500 条，
  /// 之后用菜单打开开关一条都不显示」。
  int _resolveNewStart(List<LiveMessage> messages) {
    final tail = _lastTail;
    // 首次 / 列表被清空后：只记游标，不补发历史（换房时避免一次性刷屏）。
    if (tail == null) return messages.length;
    final lowerBound = (messages.length - _maxBacktrack).clamp(0, messages.length);
    for (var i = messages.length - 1; i >= lowerBound; i--) {
      if (identical(messages[i], tail)) return i + 1;
    }
    // 找不到上次那条：列表被整体替换（换房 / 清空），按重置处理。
    return messages.length;
  }

  void _onMessages() {
    if (!mounted) return;
    final messages = _ctrl.danmakuMessages;
    if (messages.isEmpty) {
      _lastTail = null;
      if (_flying.isNotEmpty) _flying.clear();
      _stopTickerIfIdle();
      return;
    }

    final start = _resolveNewStart(messages);
    _lastTail = messages.last;
    if (start >= messages.length) return;

    if (!SettingsService.to.danmaku.enableDanmakuDisplay.v) {
      // 关闭期间只推进游标：不入队、不启动 ticker（省电），
      // 打开开关后从下一条开始正常上屏。
      if (_flying.isNotEmpty) _flying.clear();
      _stopTickerIfIdle();
      return;
    }

    final w = MediaQuery.sizeOf(context).width;
    final fontSize = _fontSize;
    for (var i = start; i < messages.length; i++) {
      final m = messages[i];
      if (m.type != LiveMessageType.chat) continue;
      if (m.message.isEmpty) continue;
      final width = _measureWidth(m, fontSize);
      final lane = _pickLane(width, w);
      final item = _FlyingDanmaku()
        ..message = m
        ..lane = lane
        ..t = 0
        ..width = width
        ..measuredFontSize = fontSize;
      if (lane >= _lastInLane.length) {
        _lastInLane.length = lane + 1;
      }
      _lastInLane[lane] = item;
      _flying.add(item);
    }
    if (_flying.isNotEmpty) _startTicker();
  }

  @override
  void dispose() {
    _msgWorker?.dispose();
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final dm = SettingsService.to.danmaku;
      final enabled = dm.enableDanmakuDisplay.v;
      if (!enabled) {
        if (_flying.isNotEmpty) _flying.clear();
        _stopTickerIfIdle();
        return const SizedBox.shrink();
      }
      final fontSize = _fontSize;
      final opacity = dm.danmakuOpacity.v.clamp(0.1, 1.0);
      final useOriginalColor = TvSettings.danmakuColorMode.v == 0;
      final w = MediaQuery.sizeOf(context).width;
      final h = MediaQuery.sizeOf(context).height;
      // 显示区域：与手机端 danmakuArea 同义（1.0 = 铺满整屏）。
      final area = dm.danmakuArea.v.clamp(0.1, 1.0);
      final overlayH = (h * area) - context.tvDp(16);
      final laneH = (fontSize * 1.5).clamp(20.0, double.infinity);
      _laneH = laneH;
      _laneCount = (overlayH / laneH).floor().clamp(1, 20);

      return IgnorePointer(
        child: SizedBox(
          width: double.infinity,
          height: laneH * _laneCount + context.tvDp(16),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              for (final item in _flying)
                Positioned(
                  left: w - item.t * (w + _itemWidth(item, fontSize)),
                  top: item.lane * _laneH,
                  child: Text(
                    // TV 端只飘正文，不带昵称（与手机端全屏弹幕一致）。
                    item.message.message,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: FontWeight.w500,
                      color: (useOriginalColor
                              ? Color.fromARGB(
                                  255, item.message.color.r, item.message.color.g, item.message.color.b)
                              : Colors.white)
                          .withValues(alpha: opacity),
                      shadows: const [
                        Shadow(blurRadius: 4, color: Colors.black, offset: Offset(1, 1)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }
}
