import 'package:pure_live/common/index.dart';
import 'package:pure_live/modules/area_rooms/area_rooms_controller.dart';

class AreaRoomsBinding extends Binding {
  @override
  List<Bind> dependencies() {
    final Site site = Get.arguments[0];
    final LiveArea subCategory = Get.arguments[1];
    final String tag = "${site.id}_${subCategory.areaId}";

    return [
      Bind.lazyPut<BasePageScrollAndStateBone<LiveRoom>>(() {
        if (site.id == Sites.douyuSite) {
          // fixedServerPageSize 必须等于接口单页实际条数，否则切片偏移会错位：
          // 斗鱼 gapi/rkc/directory/mixList 实测每页 120 条（pgcnt 随之给出），
          // 原先写 40 会让第 3 次加载直接跳到接口第 2 页，中间 80 个直播间被跳过。
          // 过滤轮播开启时 DouyuReplayPager 的 pageSize 是「输出页长」，
          // 源页大小它自己从 raw.length 推算，不受这里影响。
          return AreaServerFixedController(site, subCategory, fixedSize: 120);
        }
        if (site.id == Sites.huyaSite) {
          // 虎牙 cache.php?do=getLiveListByPage 实测 pageSize=120。
          return AreaServerFixedController(site, subCategory, fixedSize: 120);
        }
        return AreaServerRemoteController(site, subCategory);
      }, tag: tag),
    ];
  }
}
