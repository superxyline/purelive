import 'dart:async';

import 'package:pure_live/common/index.dart';
import 'package:pure_live/plugins/event_bus.dart';
import 'package:pure_live/modules/tags/live_tag.dart';
import 'package:pure_live/modules/tags/tag_management_controller.dart';
import 'package:pure_live/common/services/settings/refresh_config_controller.dart';

class FavoriteController extends LocalReactivePageController<LiveRoom> with GetTickerProviderStateMixin {
  final TagManagementController tagController = Get.find<TagManagementController>();
  final RefreshConfigController refreshConfigController = Get.find<RefreshConfigController>();

  late TabController tabController;

  final tabBottomIndex = 0.obs;
  final tabSiteIndex = 0.obs;
  final tabOnlineIndex = 0.obs;
  StreamSubscription<dynamic>? subscription;
  StreamSubscription<dynamic>? roomChangedSubscription;

  StreamSubscription<dynamic>? _configSubscription;
  Timer? _autoRefreshTimer;
  Stopwatch? _refreshStopwatch;
  Timer? _debounceTimer;
  final List<Worker> _audienceWorkers = [];

  /// 是否进入过历史页签：离开时站点 TabBar 已重建，需要同步重置站点/标签选择
  bool _historyTabVisited = false;

  final onlineRooms = <LiveRoom>[].obs;
  final offlineRooms = <LiveRoom>[].obs;
  final allRooms = <LiveRoom>[].obs;
  // 观看历史（第 4 个页签）：按 watchedAt 倒序的最近观看直播间
  final historyRooms = <LiveRoom>[].obs;
  final selectedTagId = TagManagementController.allTagKey.obs;
  final visibleTags = <LiveTag>[].obs;

  // ===== 批量管理模式 =====
  /// 是否处于多选模式（进入后点击卡片=切换选中，长按菜单禁用）。
  final selectionMode = false.obs;

  /// 已选房间的 identityKey 集合。
  final selectedKeys = <String>[].obs;

  bool isSelected(LiveRoom room) => selectedKeys.contains(room.identityKey);

  void enterSelectionMode() {
    selectionMode.value = true;
    selectedKeys.clear();
  }

  void exitSelectionMode() {
    selectionMode.value = false;
    selectedKeys.clear();
  }

  void toggleSelection(LiveRoom room) {
    final key = room.identityKey;
    if (selectedKeys.contains(key)) {
      selectedKeys.remove(key);
    } else {
      selectedKeys.add(key);
    }
  }

  /// 按当前过滤结果全选/反选。
  void selectAllVisible() {
    final visible = getFilteredRooms();
    if (visible.every((r) => selectedKeys.contains(r.identityKey))) {
      for (final room in visible) {
        selectedKeys.remove(room.identityKey);
      }
    } else {
      for (final room in visible) {
        if (!selectedKeys.contains(room.identityKey)) selectedKeys.add(room.identityKey);
      }
    }
  }

  /// 批量移出已选房间。
  void batchRemoveSelected() {
    final keys = selectedKeys.toSet();
    final rooms = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
    rooms.removeWhere((r) => keys.contains(r.identityKey));
    SettingsService.to.fav.favoriteRooms.v = rooms;
    SmartDialog.showToast(i18n('batch_removed'));
    exitSelectionMode();
  }

  /// 批量设置备注（留空=清除）。
  void batchSetNote(String note) {
    final keys = selectedKeys.toSet();
    final rooms = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
    for (final r in rooms) {
      if (keys.contains(r.identityKey)) r.note = note;
    }
    SettingsService.to.fav.favoriteRooms.v = rooms;
    SmartDialog.showToast(i18n('note_saved'));
  }

  /// 批量合并标签（并集）。
  void batchAddTags(List<String> tagIds) {
    final keys = selectedKeys.toSet();
    final rooms = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
    for (final r in rooms) {
      if (!keys.contains(r.identityKey)) continue;
      final merged = List<String>.from(r.tagIds);
      for (final id in tagIds) {
        if (!merged.contains(id)) merged.add(id);
      }
      r.tagIds = merged;
    }
    SettingsService.to.fav.favoriteRooms.v = rooms;
    SmartDialog.showToast(i18n('batch_tags_applied'));
  }

  FavoriteController() : super();

  @override
  void onInit() {
    super.onInit();

    tabController = TabController(length: 4, vsync: this);

    debounce(SettingsService.to.fav.favoriteRooms, (_) => applyLocalFilter(), time: const Duration(milliseconds: 1000));

    ever(selectedTagId, (_) => applyLocalFilter());
    ever(tabSiteIndex, (_) => applyLocalFilter());
    ever(tabOnlineIndex, (_) => applyLocalFilter());
    ever(tagController.tags, (_) => applyLocalFilter());
    ever(tagController.roomTagsMap, (_) => applyLocalFilter());
    _audienceWorkers.add(ever(SettingsService.to.app.preferRealOnlineCounts, (_) => applyLocalFilter()));
    _audienceWorkers.add(ever(SettingsService.to.app.realOnlinePlatforms, (_) => applyLocalFilter()));
    // 观看历史：存储变化（记录/裁剪/清空）即同步到页签数据源
    _audienceWorkers.add(ever(SettingsService.to.fav.watchHistory, (_) => syncHistory()));
    syncHistory();
    // 置顶切换：立即重排并落到显示池
    _audienceWorkers.add(ever(SettingsService.to.fav.pinnedRooms, (_) {
      syncRooms();
      applyLocalFilter();
    }));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      applyLocalFilter();
      // 冷启动：列表先用缓存渲染，随后跑一轮轻量详情刷新（light），把在线房间
      // 尽快顶上来。不显示加载态、不阻塞界面。
      unawaited(_refreshRooms(getAllRooms()));
    });

    tabController.addListener(() {
      if (tabOnlineIndex.value != tabController.index) {
        tabOnlineIndex.value = tabController.index;
        // 全量展示模式下 currentPage 已无分页语义（loadMore 不再切片）
        // 历史页签没有站点/标签筛选（DefaultTabController 被移出渲染树），
        // 回到收藏页签时站点 TabBar 已重建为第一项，同步数据源索引，
        // 避免站点选中项与过滤数据不一致。
        if (tabController.index == 3) {
          _historyTabVisited = true;
        } else if (_historyTabVisited) {
          _historyTabVisited = false;
          tabSiteIndex.value = 0;
          selectedTagId.value = TagManagementController.allTagKey;
        }
        applyLocalFilter();
      }
    });

    _setupRefreshStrategy();
    _bindLifecycle();
    _configSubscription = refreshConfigController.configChanges.listen((config) {
      _setupRefreshStrategy();
    });

    listenFavorite();
    listenRoomChanged();
  }

  void _setupRefreshStrategy() {
    _autoRefreshTimer?.cancel();
    final bool isEnabled = refreshConfigController.autoRefreshFavorite.value;
    final int interval = refreshConfigController.autoRefreshInterval.value;
    if (isEnabled && interval > 0) {
      _autoRefreshTimer = Timer.periodic(Duration(minutes: interval), (timer) => refreshData());
    }
  }

  /// 回到前台时刷新：关注列表是常驻控制器，切走再回来不会重新触发 onInit，
  /// 列表会一直停在上次刷新的状态（自动刷新又默认关闭）。距离上次刷新超过
  /// [resumeRefreshThreshold] 才触发，避免切个输入法 / 弹个权限框就重刷一遍。
  static const Duration resumeRefreshThreshold = Duration(seconds: 60);
  DateTime? _lastRefreshAt;
  AppLifecycleListener? _lifecycleListener;

  void _bindLifecycle() {
    _lifecycleListener = AppLifecycleListener(
      onStateChange: (AppLifecycleState state) {
        if (state != AppLifecycleState.resumed) return;
        final last = _lastRefreshAt;
        if (last != null && DateTime.now().difference(last) < resumeRefreshThreshold) return;
        unawaited(refreshData());
      },
    );
  }

  void debounceRefresh() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      _fullRefreshRooms();
    });
  }

  @override
  void onClose() {
    tabController.dispose();
    subscription?.cancel();
    roomChangedSubscription?.cancel();
    _configSubscription?.cancel();
    _autoRefreshTimer?.cancel();
    _debounceTimer?.cancel();
    _lifecycleListener?.dispose();
    for (final worker in _audienceWorkers) {
      worker.dispose();
    }
    super.onClose();
  }

  void listenFavorite() {
    subscription = EventBus.instance.listen('refresh_favorite_rooms', (data) {
      debounceRefresh();
    });
  }

  void listenRoomChanged() {
    roomChangedSubscription = EventBus.instance.listen('refresh_room_changed', (data) {
      syncRooms();
    });
  }

  void changeSelectedTag(String tagId) {
    selectedTagId.value = tagId;
    applyLocalFilter();
  }

  void updateRoomTags(LiveRoom room, List<String> newTagIds) {
    tagController.setRoomTags(room.identityKey, newTagIds, legacyRoomId: room.roomId.toString());
    applyLocalFilter();
  }

  List<LiveRoom> getAllRooms() {
    return List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
  }

  bool _roomMatchesSelectedTag(LiveRoom room) {
    final tagId = selectedTagId.value;
    // 分区自动标签按 room.area 匹配（跨平台同分区归到同一标签，如斗鱼/虎牙的 CS2）
    final areaName = TagManagementController.areaNameFromTagId(tagId);
    if (areaName != null) {
      return room.area?.trim() == areaName;
    }
    return tagController.getTagsForRoom(room).contains(tagId);
  }

  List<LiveRoom> getFilteredRoomsIgnoringLiveStatus() {
    final List<LiveRoom> source = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);

    final currentAvailableSites = Sites().availableSites(containsAll: true);
    if (tabSiteIndex.value < 0 || tabSiteIndex.value >= currentAvailableSites.length) {
      return [];
    }

    final activeSite = currentAvailableSites[tabSiteIndex.value];
    List<LiveRoom> siteFiltered = source;

    if (activeSite.id != Sites.allSite) {
      siteFiltered = source.where((room) {
        return room.platform?.toUpperCase() == activeSite.id.toUpperCase();
      }).toList();
    }

    if (selectedTagId.value == TagManagementController.allTagKey) {
      return siteFiltered;
    }

    return siteFiltered.where(_roomMatchesSelectedTag).toList();
  }

  List<LiveRoom> getFilteredRooms() {
    syncRooms();

    List<LiveRoom> source;

    switch (tabOnlineIndex.value) {
      case 0:
        source = onlineRooms;
        break;

      case 1:
        source = offlineRooms;
        break;

      case 2:
        source = allRooms;
        break;

      default:
        source = onlineRooms;
    }

    final currentAvailableSites = Sites().availableSites(containsAll: true);
    if (tabSiteIndex.value < 0 || tabSiteIndex.value >= currentAvailableSites.length) {
      return [];
    }

    final activeSite = currentAvailableSites[tabSiteIndex.value];
    List<LiveRoom> siteFiltered = source;

    if (activeSite.id != Sites.allSite) {
      siteFiltered = source.where((room) {
        return room.platform?.toUpperCase() == activeSite.id.toUpperCase();
      }).toList();
    }

    if (selectedTagId.value == TagManagementController.allTagKey) {
      return siteFiltered;
    }

    return siteFiltered.where(_roomMatchesSelectedTag).toList();
  }

  /// 同步观看历史页签数据源：存储本身按 watchedAt 倒序维护，直接拷贝展示。
  void syncHistory() {
    historyRooms.assignAll(SettingsService.to.fav.watchHistory.v);
  }

  /// 清空观看历史（带确认，由页面调用）。
  void clearHistory() {
    SettingsService.to.fav.clearWatchHistory();
  }

  void syncRooms() {
    onlineRooms.clear();
    offlineRooms.clear();
    allRooms.clear();

    final List<LiveRoom> roomsBase = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
    onlineRooms.addAll(roomsBase.where((r) => r.liveStatus == LiveStatus.live && r.isRecord == false));

    offlineRooms.addAll(roomsBase.where((r) => r.liveStatus != LiveStatus.live));

    allRooms.addAll(roomsBase);

    final currentAvailableSites = Sites().availableSites(containsAll: true);
    visibleTags.clear();

    if (tabSiteIndex.value >= 0 && tabSiteIndex.value < currentAvailableSites.length) {
      final activeSite = currentAvailableSites[tabSiteIndex.value];
      List<LiveRoom> target;

      switch (tabOnlineIndex.value) {
        case 0:
          target = onlineRooms;
          break;

        case 1:
          target = offlineRooms;
          break;

        case 2:
          target = allRooms;
          break;

        default:
          target = onlineRooms;
      }
      final Set<String> tagIds = {};
      final Set<String> areaNames = {};

      for (var room in target) {
        if (activeSite.id == Sites.allSite || room.platform?.toUpperCase() == activeSite.id.toUpperCase()) {
          tagIds.addAll(tagController.getTagsForRoom(room));
          final area = room.area?.trim() ?? '';
          if (area.isNotEmpty) areaNames.add(area);
        }
      }

      final tags = tagController.tags.where((t) => tagIds.contains(t.id)).toList();
      tags.sort((a, b) => a.order.compareTo(b.order));
      // 分区自动标签：来源于房间自身的 area 字段，动态生成不落盘，
      // 排在用户自定义标签之后，按名称排序。
      final areaTags = areaNames
          .map((name) => LiveTag(id: TagManagementController.areaTagId(name), name: name))
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      visibleTags.assignAll(tags + areaTags);
    }

    onlineRooms.sort((a, b) {
      // 开播即置顶：置顶的直播间开播后恒排最前，置顶组内仍按原有排序
      final int pa = _pinnedSortValue(a);
      final int pb = _pinnedSortValue(b);
      if (pa != pb) return pb.compareTo(pa);
      if (selectedTagId.value == TagManagementController.allTagKey) {
        return _audienceSortValue(b).compareTo(_audienceSortValue(a));
      }
      int sa = _getRoomTagScore(a);
      int sb = _getRoomTagScore(b);
      if (sa != sb) return sb.compareTo(sa);
      return _audienceSortValue(b).compareTo(_audienceSortValue(a));
    });
    // 全部关注（已关注标签）：直播优先，其次按热度排序
    allRooms.sort((a, b) {
      int la = a.liveStatus == LiveStatus.live ? 1 : 0;
      int lb = b.liveStatus == LiveStatus.live ? 1 : 0;
      if (la != lb) return lb.compareTo(la);
      // 直播组内再置顶：置顶的直播间开播后排在其他开播直播间之前
      final int pa = _pinnedSortValue(a);
      final int pb = _pinnedSortValue(b);
      if (pa != pb) return pb.compareTo(pa);
      if (selectedTagId.value == TagManagementController.allTagKey) {
        return _audienceSortValue(b).compareTo(_audienceSortValue(a));
      }
      int sa = _getRoomTagScore(a);
      int sb = _getRoomTagScore(b);
      if (sa != sb) return sb.compareTo(sa);
      return _audienceSortValue(b).compareTo(_audienceSortValue(a));
    });
  }

  /// 开播即置顶的排序权重：置顶且开播=1，其余=0（未开播的置顶房间不置顶）。
  int _pinnedSortValue(LiveRoom room) {
    return (room.liveStatus == LiveStatus.live && SettingsService.to.fav.isPinned(room)) ? 1 : 0;
  }

  int _audienceSortValue(LiveRoom room) {
    final app = SettingsService.to.app;
    return room.audienceSortValue(
      preferRealOnline: app.preferRealOnlineCounts.v,
      platformEnabled: app.isRealOnlineEnabledFor(room.platform),
    );
  }

  int _getRoomTagScore(LiveRoom room) {
    final ids = tagController.getTagsForRoom(room);
    if (ids.isEmpty) return 0;

    int highest = 0;
    const maxScore = 1000000;

    for (var id in ids) {
      final idx = tagController.tags.indexWhere((t) => id == t.id);
      if (idx != -1) {
        final tag = tagController.tags[idx];
        final score = maxScore - tag.order * 100;
        if (score > highest) highest = score;
      }
    }
    return highest;
  }

  void applyLocalFilter() {
    final filtered = getFilteredRooms();
    updateLocalReactivePool(filtered);
  }

  @override
  Future<void> refreshData() async {
    currentPage = 1;
    await _fullRefreshFilterRooms();
  }

  Future<void> _fullRefreshFilterRooms() async {
    loadding.value = true;
    final roomsToRefresh = getFilteredRoomsIgnoringLiveStatus();
    try {
      await _refreshRooms(roomsToRefresh);
    } finally {
      applyLocalFilter();
      loadding.value = false;
      _lastRefreshAt = DateTime.now();
      EventBus.instance.emit('refresh_favorite_finish', true);
    }
  }

  Future<void> _fullRefreshRooms() async {
    loadding.value = true;
    final roomsToRefresh = getAllRooms();
    try {
      await _refreshRooms(roomsToRefresh);
    } finally {
      applyLocalFilter();
      loadding.value = false;
      _lastRefreshAt = DateTime.now();
      EventBus.instance.emit('refresh_favorite_finish', true);
    }
  }

  /// 单个详情请求超时：个别房间卡住时不拖垮整轮。
  static const Duration _detailTimeout = Duration(seconds: 8);

  /// 整轮刷新是否在途：下拉 / 定时 / 回前台叠加时不重复打接口。
  bool _refreshing = false;

  /// 整轮刷新：单通道 + 并发池流式。
  ///
  /// **为什么不再分「状态快通道 + 详情通道」两段**（2026-12-12 改）：
  /// 原实现每轮先把所有房间的 `getLiveStatus` 跑完，再跑 `getRoomDetail(light)`，
  /// 每个房间被打两轮网络请求，而 `getRoomDetail(light)` 本身已经带回开播状态。
  /// 更糟的是斗鱼 / 抖音的 `getLiveStatus` 内部就是**不带 light 的完整**
  /// `getRoomDetail`——比详情刷新还贵（斗鱼多打一次粉丝接口、抖音可能多打一次
  /// 匿名 cookie），等于把最贵的请求跑了两遍：
  ///
  /// | 平台 | 旧：状态 + 详情 | 新：只详情 |
  /// |---|---|---|
  /// | 斗鱼 | betard ×2 + 粉丝 ×1 | betard ×1 |
  /// | 抖音 | enter ×2（+ cookie） | enter ×1 |
  /// | B站 | get_info + getInfoByRoom + room_init | getInfoByRoom + room_init |
  /// | 虎牙 | 房间页 + profileRoom | profileRoom |
  ///
  /// 两段还是串行 await 的，总耗时是两段相加；详情通道又按批 await（批内最慢
  /// 的拖住整批）。合并成单通道并发池后请求数砍掉一半以上，且谁先返回谁先推
  /// 界面——「已开播」页签不用等整轮结束才更新。
  Future<void> _refreshRooms(List<LiveRoom> rooms) async {
    if (_refreshing) return;
    final valid = rooms.where((r) => (r.platform?.isNotEmpty ?? false) && r.roomId != null).toList();
    if (valid.isEmpty) return;

    _refreshing = true;
    _refreshStopwatch = Stopwatch()..start();

    final int concurrency = refreshConfigController.maxConcurrentRefresh.value > 0
        ? refreshConfigController.maxConcurrentRefresh.value
        : 6;

    var dirty = false;
    var lastPush = DateTime.now();

    // 本轮结果（identityKey → 新房间），flush 时合并进【最新】的收藏列表。
    // 直接持有列表快照整体覆盖写回会与并行的其它写入（置顶、标签、备注）
    // 互相回滚，表现为列表偶发大面积异常。
    final updates = <String, LiveRoom>{};

    // 结果节流推送：400ms 合并一次，既让卡片尽快更新又避免大列表反复重排。
    void flush({bool force = false}) {
      if (!dirty) return;
      final now = DateTime.now();
      if (!force && now.difference(lastPush) < _progressivePushInterval) return;
      lastPush = now;
      dirty = false;

      final latest = List<LiveRoom>.from(SettingsService.to.fav.favoriteRooms.v);
      var merged = false;
      updates.forEach((key, updated) {
        final idx = latest.indexWhere((e) => e.identityKey == key);
        if (idx == -1) return;
        latest[idx] = updated;
        merged = true;
      });
      updates.clear();
      if (!merged) return;
      // 必须传新列表实例：Rx 对同一个对象不判为变化，既不通知界面也不写盘。
      SettingsService.to.fav.favoriteRooms.v = latest;
      applyLocalFilter();
    }

    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= valid.length) return;
        final room = valid[i];
        final detail = await _fetchDetailForList(room);
        // 失败 / 接口降级返回空对象：保留上一次的状态与卡片，不落盘。
        if (detail == null) continue;
        updates[room.identityKey] = detail;
        dirty = true;
        flush();
      }
    }

    try {
      await Future.wait(List.generate(concurrency.clamp(1, valid.length), (_) => worker()));
    } finally {
      flush(force: true);
      _refreshing = false;
      _refreshStopwatch?.stop();
      _refreshStopwatch = null;
    }
  }

  /// 拉单个房间的列表用详情（light）。
  ///
  /// 返回 null 表示本次结果不可信，调用方保留上一次数据：
  /// - 请求失败 / 超时
  /// - 平台返回空对象（接口降级），靠 [LiveRoom.hasUsableCardData] 判定
  ///
  /// **不做「下播复核」**：旧实现对「之前在线、这次离线」的房间要再查一遍才
  /// 接受，理由是防接口降级误判。但那等于把最贵的请求再打一遍（斗鱼一个下播
  /// 房间 = betard ×3 + 粉丝 ×2），是刷新慢的一大来源。现在靠 [hasUsableCardData]
  /// 兜底：真降级时平台返回的是空对象，会被这条判定挡住；返回了完整卡片却标
  /// 离线，就是真的下播了。
  Future<LiveRoom?> _fetchDetailForList(LiveRoom room) async {
    final LiveRoom detail;
    try {
      detail = await Sites.of(room.platform!)
          .liveSite
          .getRoomDetail(roomId: room.roomId!, platform: room.platform!, light: true)
          .timeout(_detailTimeout);
    } catch (_) {
      // 查询失败≠离线：保留上一次状态。
      return null;
    }
    if (!detail.hasUsableCardData) return null;

    final previous = SettingsService.to.fav.favoriteRooms.v.firstWhere(
      (e) => e.identityKey == room.identityKey,
      orElse: () => room,
    );
    // 平台详情接口不认识本地标签 / 备注，原样保留。
    detail.tagIds = List<String>.from(previous.tagIds);
    detail.note = previous.note;
    // 开播中的房间若本次没取到开播时间（多为接口被风控降级），保留上一次的值，
    // 避免角标被静默清掉。
    if (detail.liveStartTime == null &&
        detail.liveStatus == LiveStatus.live &&
        previous.liveStartTime != null) {
      detail.liveStartTime = previous.liveStartTime;
    }
    return detail;
  }

  /// 分批增量推到界面的最小间隔：既让卡片尽快更新，又避免大列表反复
  /// 触发排序/标签匹配而卡顿。
  static const Duration _progressivePushInterval = Duration(milliseconds: 400);
}
