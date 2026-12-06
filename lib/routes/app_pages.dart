import 'package:pure_live/common/index.dart';
import 'package:pure_live/common/widgets/toolbar_scroll_to_top.dart';
import 'package:pure_live/modules/web_search/web_search_page.dart';
import 'package:pure_live/modules/home/home_page.dart';
import 'package:pure_live/modules/about/about_page.dart';
import 'package:pure_live/modules/areas/areas_page.dart';
import 'package:pure_live/modules/search/search_page.dart';
import 'package:pure_live/modules/backup/backup_page.dart';
import 'package:pure_live/modules/splash/splash_screen.dart';
import 'package:pure_live/modules/web_dav/web_dav_page.dart';
import 'package:pure_live/modules/toolbox/toolbox_page.dart';
import 'package:pure_live/modules/account/account_bing.dart';
import 'package:pure_live/modules/account/account_page.dart';
import 'package:pure_live/modules/popular/popular_page.dart';
import 'package:pure_live/modules/search/search_binding.dart';
import 'package:pure_live/modules/favorite/favorite_page.dart';
import 'package:pure_live/modules/settings/settings_page.dart';
import 'package:pure_live/modules/web_dav/web_dav_binding.dart';
import 'package:pure_live/modules/toolbox/boolbox_binding.dart';
import 'package:pure_live/modules/tags/tag_management_page.dart';
import 'package:pure_live/modules/hot_areas/hot_areas_page.dart';
import 'package:pure_live/modules/shield/danmu_shield_page.dart';
import 'package:pure_live/modules/settings/settings_binding.dart';
import 'package:pure_live/modules/areas/favorite_areas_page.dart';
import 'package:pure_live/modules/area_rooms/area_rooms_page.dart';
import 'package:pure_live/modules/tags/tag_management_binding.dart';
import 'package:pure_live/modules/hot_areas/hot_areas_binding.dart';
import 'package:pure_live/modules/shield/danmu_shield_binding.dart';
import 'package:pure_live/modules/areas/favorite_areas_binding.dart';
import 'package:pure_live/modules/account/huya/huya_cookie_page.dart';
import 'package:pure_live/modules/area_rooms/area_rooms_binding.dart';
import 'package:pure_live/modules/account/bilibili/qr_login_page.dart';
import 'package:pure_live/modules/account/bilibili/bilibili_bings.dart';
import 'package:pure_live/modules/account/bilibili/web_login_page.dart';
import 'package:pure_live/modules/live_play/widgets/live_play_page.dart';
import 'package:pure_live/modules/account/huya/huya_cookie_binding.dart';
import 'package:pure_live/modules/account/huya/huya_web_login_page.dart';
import 'package:pure_live/modules/account/huya/huya_web_login_binding.dart';
import 'package:pure_live/modules/account/douyu/douyu_web_login_page.dart';
import 'package:pure_live/modules/account/douyu/douyu_web_login_binding.dart';
import 'package:pure_live/modules/account/douyin/douyin_cookie_page.dart';
import 'package:pure_live/modules/account/douyin/douyin_web_login_page.dart';
import 'package:pure_live/modules/account/douyin/douyin_web_login_binding.dart';
import 'package:pure_live/modules/live_play/bindings/live_play_binding.dart';
import 'package:pure_live/modules/account/douyin/douyin_cookie_binding.dart';
import 'package:pure_live/modules/account/kuaishou/kuaishou_cookie_page.dart';
import 'package:pure_live/modules/account/kuaishou/kuaishou_cookie_binding.dart';
import 'package:pure_live/modules/account/kuaishou/kuaishou_web_login_page.dart';
import 'package:pure_live/modules/account/kuaishou/kuaishou_web_login_binding.dart';
import 'package:pure_live/modules/esports/esports_binding.dart';
import 'package:pure_live/modules/esports/esports_page.dart';

class AppPages {
  AppPages._();

  /// 不套「双击工具栏回顶部」外壳的路由：播放页、启动页没有可回顶的列表。
  static const Set<String> _routesWithoutToolBarShell = {RoutePath.kLivePlay, RoutePath.kSplash};

  /// 每个路由页面外面套一层 [ToolBarScrollToTop]：双击状态栏下方一行（标题/页签）
  /// 让本页主列表回到顶部。外壳只旁听指针，不改变页面原有的触摸响应。
  static List<GetPage> _withToolBarScrollToTop(List<GetPage> pages) => [
    for (final page in pages)
      if (_routesWithoutToolBarShell.contains(page.name))
        page
      else
        page.copyWith(page: () => ToolBarScrollToTop(child: page.page())),
  ];

  static final routes = _withToolBarScrollToTop([
    GetPage(name: RoutePath.kInitial, page: HomePage.new, participatesInRootNavigator: true, preventDuplicates: true),
    GetPage(name: RoutePath.kFavorite, page: FavoritePage.new),
    GetPage(name: RoutePath.kPopular, page: PopularPage.new),
    GetPage(name: RoutePath.kAreas, page: AreasPage.new),
    GetPage(name: RoutePath.kSettings, page: SettingsPage.new, bindings: [SettingsBinding()]),
    GetPage(name: RoutePath.kSearch, page: SearchPage.new, bindings: [SearchBinding()]),

    GetPage(name: RoutePath.kEsports, page: () => const EsportsPage(), bindings: [EsportsBinding()]),
    GetPage(name: RoutePath.kBackup, page: BackupPage.new),
    GetPage(name: RoutePath.kAbout, page: AboutPage.new),
    GetPage(
      name: RoutePath.kAreaRooms,
      page: () => AreasRoomPage(site: Get.arguments[0], subCategory: Get.arguments[1]),
      bindings: [AreaRoomsBinding()],
    ),
    GetPage(
      name: RoutePath.kLivePlay,
      page: () => LivePlayPage(),
      preventDuplicates: false,
      // 直播间返回统一走页面内 PopScope（含全屏/半屏/PiP 分级处理）；
      // 显式关闭 GetX 手势直 pop 路径，避免滑动返回绕过全屏判断直接退出直播间。
      popGesture: false,
      bindings: [LivePlayBinding()],
    ),
    //账号设置
    GetPage(name: RoutePath.kSettingsAccount, page: () => const AccountPage(), bindings: [AccountBinding()]),
    //哔哩哔哩Web登录
    GetPage(
      name: RoutePath.kBiliBiliWebLogin,
      page: () => const BiliBiliWebLoginPage(),
      bindings: [BilibiliWebLoginBinding()],
    ),
    //哔哩哔哩二维码登录
    GetPage(
      name: RoutePath.kBiliBiliQRLogin,
      page: () => const BiliBiliQRLoginPage(),
      bindings: [BilibiliQrLoginBinding()],
    ),
    GetPage(
      name: RoutePath.kSettingsDanmuShield,
      page: () => const DanmuShieldPage(),
      bindings: [DanmuShieldBinding()],
    ),
    GetPage(name: RoutePath.kSettingsHotAreas, page: () => const HotAreasPage(), bindings: [HotAreasBinding()]),

    GetPage(name: RoutePath.kToolbox, page: () => const ToolBoxPage(), bindings: [ToolBoxBinding()]),

    GetPage(name: RoutePath.kWebSearch, page: () => const WebSearchPage()),

    GetPage(name: RoutePath.kFavoriteAreas, page: () => const FavoriteAreasPage(), bindings: [FavoriteAreasBinding()]),

    GetPage(name: RoutePath.kHuyaCookie, page: () => const HuyaCookiePage(), bindings: [HuyaCookieBinding()]),

    GetPage(name: RoutePath.kHuyaWebLogin, page: () => const HuyaWebLoginPage(), bindings: [HuyaWebLoginBinding()]),

    GetPage(name: RoutePath.kDouyuWebLogin, page: () => const DouyuWebLoginPage(), bindings: [DouyuWebLoginBinding()]),

    GetPage(name: RoutePath.kDouyinCookie, page: () => const DouyinCookiePage(), bindings: [DouyinCookieBinding()]),

    GetPage(name: RoutePath.kDouyinWebLogin, page: () => const DouyinWebLoginPage(), bindings: [DouyinWebLoginBinding()]),

    GetPage(name: RoutePath.kKuaishouCookie, page: () => const KuaishouCookiePage(), bindings: [KuaishouCookieBinding()]),

    GetPage(name: RoutePath.kKuaishouWebLogin, page: () => const KuaishouWebLoginPage(), bindings: [KuaishouWebLoginBinding()]),

    GetPage(name: RoutePath.kWebDavPage, page: () => WebDavPage(), bindings: [WebDavBinding()]),

    GetPage(
      name: RoutePath.kSplash,
      page: () {
        // 判断是否为夜间模式
        final bool isDarkMode = Get.isDarkMode;

        // 根据模式选择渐变色
        final LinearGradient bgGradient = isDarkMode
            ? const LinearGradient(
                colors: [Color(0xFF0D1B2A), Color(0xFF1B263B), Color(0xFF141E27)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : const LinearGradient(
                colors: [Color(0xFFE0F7FA), Color(0xFFB2EBF2), Color(0xFF80DEEA)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              );

        // 夜间模式下的文字颜色
        final Color textColor = isDarkMode ? Colors.white70 : Colors.black54;

        return SplashScreen(
          bgGradient: bgGradient,
          logo: Image.asset('assets/icons/icon.png', width: 150),
          showTextLogo: true,
          logoText: i18n("welcome_use"),
          textStyle: AppTextStyles.t20.copyWith(fontWeight: FontWeight.bold, color: textColor),
          loaderType: LoaderType.progressBar,
          onNextPressed: () {
            Get.offAllNamed(RoutePath.kInitial);
          },
          duration: const Duration(seconds: 1),
        );
      },
    ),

    GetPage(name: RoutePath.kSettingsTags, page: () => const TagManagementPage(), bindings: [TagManagementBinding()]),
  ]);
}
