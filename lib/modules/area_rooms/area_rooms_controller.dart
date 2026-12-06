import 'package:pure_live/common/index.dart';
import 'package:pure_live/core/site/douyu/douyu_replay_pager.dart';

class AreaServerAllController extends ServerAllPageController<LiveRoom> {
  final Site site;
  final LiveArea subCategory;
  AreaServerAllController(this.site, this.subCategory);

  @override
  Future<List<LiveRoom>> fetchAllServerData() async {
    try {
      final result = await site.liveSite.getCategoryRooms(subCategory, page: currentPage);
      for (var element in result) {
        element.area = subCategory.areaName;
      }
      return result;
    } catch (e) {
      if (e.toString().contains("-352") ||
          (e.toString().contains("NoSuchMethodError") && e.toString().contains("'[]'"))) {
        notLogin.value = true;
        return [];
      }
      rethrow;
    }
  }
}

class AreaServerFixedController extends ServerFixedPageController<LiveRoom> {
  final Site site;
  final LiveArea subCategory;

  AreaServerFixedController(this.site, this.subCategory, {required int fixedSize})
    : super(fixedServerPageSize: fixedSize);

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
    try {
      final result =
          site.id == Sites.douyuSite && SettingsService.to.app.hideDouyuReplay.v
          ? await (_replayPager ??= DouyuReplayPager(
              pageSize: fixedSize,
              fetchPage: (page) => site.liveSite.getCategoryRooms(subCategory, page: page),
            )).page(bigPage)
          : await site.liveSite.getCategoryRooms(subCategory, page: bigPage);
      for (var element in result) {
        element.area = subCategory.areaName;
      }
      return result;
    } catch (e) {
      if (e.toString().contains("-352") ||
          (e.toString().contains("NoSuchMethodError") && e.toString().contains("'[]'"))) {
        notLogin.value = true;
        return [];
      }
      rethrow;
    }
  }
}

class AreaServerRemoteController extends ServerRemotePageController<LiveRoom> {
  final Site site;
  final LiveArea subCategory;
  AreaServerRemoteController(this.site, this.subCategory);

  @override
  Future<List<LiveRoom>> fetchNetworkData(int page, int pageSize) async {
    try {
      final result = await site.liveSite.getCategoryRooms(subCategory, page: page);
      for (var element in result) {
        element.area = subCategory.areaName;
      }
      return result;
    } catch (e) {
      if (e.toString().contains("-352") ||
          (e.toString().contains("NoSuchMethodError") && e.toString().contains("'[]'"))) {
        notLogin.value = true;
        return [];
      }
      rethrow;
    }
  }
}
