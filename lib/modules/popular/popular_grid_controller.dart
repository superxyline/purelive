import 'package:pure_live/common/index.dart';
import 'package:pure_live/core/site/douyu/douyu_replay_pager.dart';

class PopularLocalReactiveController extends LocalReactivePageController<LiveRoom> {
  final Site site;
  PopularLocalReactiveController(this.site) {
    onExternalRefresh = () async {
      await loadData();
    };
  }

  @override
  Future<void> loadData() async {
    loadding.value = true;
    pageEmpty.value = false;
    try {
      final rooms = await getLocalRawData();
      updateLocalReactivePool(rooms);
    } catch (e) {
      list.clear();
      pageEmpty.value = true;
    } finally {
      loadding.value = false;
    }
  }

  Future<List<LiveRoom>> getLocalRawData() async {
    try {
      return await site.liveSite.getRecommendRooms(page: 1, pageSize: pageSize.value);
    } catch (e) {
      return [];
    }
  }

  Future<List<LiveRoom>> refreshNetworkStatus(List<LiveRoom> currentPool, int page, int pageSize) async {
    try {
      return await site.liveSite.getRecommendRooms(page: page, pageSize: pageSize);
    } catch (e) {
      if (e.toString().contains("NoSuchMethodError") && e.toString().contains("'[]'")) {
        throw Exception("loginRequired");
      }
      rethrow;
    }
  }
}

class PopularServerAllController extends ServerAllPageController<LiveRoom> {
  final Site site;
  PopularServerAllController(this.site);

  @override
  Future<List<LiveRoom>> fetchAllServerData() async {
    return await site.liveSite.getRecommendRooms(page: currentPage, pageSize: pageSize.value);
  }
}

class PopularServerFixedController extends ServerFixedPageController<LiveRoom> {
  final Site site;

  PopularServerFixedController(this.site, {required int fixedSize}) : super(fixedServerPageSize: fixedSize);

  /// 斗鱼「过滤轮播」开启时的分页缓冲（见 DouyuReplayPager）；关闭时为 null。
  DouyuReplayPager? _replayPager;
  Worker? _replayFilterWorker;

  @override
  void onInit() {
    super.onInit();
    if (site.id == Sites.douyuSite) {
      // 长按斗鱼页签或在设置里切换开关后，已打开的斗鱼列表跟着刷新。
      _replayFilterWorker = ever<bool>(SettingsService.to.app.hideDouyuReplay, (_) {
        _replayPager = null;
        refreshData();
      });
    }
  }

  @override
  void onClose() {
    _replayFilterWorker?.dispose();
    super.onClose();
  }

  @override
  Future<List<LiveRoom>> fetchFixedNetworkData(int bigPage, int fixedSize) async {
    if (site.id == Sites.douyuSite && SettingsService.to.app.hideDouyuReplay.v) {
      return (_replayPager ??= DouyuReplayPager(
        pageSize: fixedSize,
        fetchPage: (page) => site.liveSite.getRecommendRooms(page: page, pageSize: fixedSize),
      )).page(bigPage);
    }
    return await site.liveSite.getRecommendRooms(page: bigPage, pageSize: fixedSize);
  }
}

class PopularServerRemoteController extends ServerRemotePageController<LiveRoom> {
  final Site site;
  PopularServerRemoteController(this.site);

  @override
  Future<List<LiveRoom>> fetchNetworkData(int page, int pageSize) async {
    return await site.liveSite.getRecommendRooms(page: page, pageSize: pageSize);
  }
}
