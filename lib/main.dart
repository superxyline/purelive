import 'dart:async';
import 'package:pure_live/modules/backup/lan_sync_confirm.dart';

import 'package:flutter/services.dart';
import 'package:pure_live/common/index.dart';
import 'package:pure_live/routes/app_navigation.dart';
import 'package:pure_live/common/consts/app_consts.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:pure_live/common/global/initialized.dart';
import 'package:pure_live/player/utils/player_consts.dart';
import 'package:pure_live/player/models/player_engine.dart';
import 'package:pure_live/routes/route_observer_controller.dart';
import 'package:pure_live/modules/esports/esports_controller.dart';
import 'package:pure_live/common/utils/update_checker.dart';
import 'package:pure_live/modules/esports/esports_reminder_service.dart';
import 'package:pure_live/domains/wallpaper/domain/background_controller.dart';
import 'package:pure_live/common/services/share_intent_service.dart';
import 'package:pure_live/tv/core/tv_device_service.dart';
import 'package:pure_live/tv/core/tv_back_guard.dart';
import 'package:pure_live/tv/tv_app.dart';

/// 安卓返回键修复：MIUI 手势返回有时以按键事件（KEYCODE_BACK→goBack）形式
/// 送入 Flutter 键盘管线，而引擎对该键的"重派发→onBackPressed"链路存在丢事件
/// 的情况（表现为滑动返回偶尔完全无反应）。这里在 Dart 层直接接管 goBack 键，
/// 走与系统返回一致的 RouterDelegate.popRoute（尊重 PopScope/弹窗/全屏拦截）。
/// 处理后返回 true 告知引擎"已处理"，避免引擎重派发造成双击返回。
///
/// 🔴 TV 必须排除：此 handler 位于 hardware 层（先于 Focus 树执行），TV 下
/// 它会把 BACK 直接变成 popRoute→maybePop，导致 TV 各页面精心写的 Focus
/// 分级返回（播放页收 UI→关信息卡→退房；搜索页输入态收键盘；主页双击
/// 退出判定）全部收不到事件——SmartDialog/Navigator 弹窗开着时 maybePop
/// 弹的是弹窗底下的页面，一次返回弹窗+页面一起消失（"连退两次"）。
/// TV 的返回交给标准管线：页面 Focus 分级处理 → 未处理走引擎 popRoute。
bool _backKeyHandler(KeyEvent event) {
  if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.goBack) {
    return false;
  }
  if (TvDeviceService.isTv) {
    return false;
  }
  final context = Get.context;
  if (context == null) return false;
  final routerState = Router.maybeOf(context);
  final delegate = routerState?.routerDelegate;
  if (delegate is GetDelegate) {
    unawaited(delegate.popRoute());
    return true;
  }
  return false;
}

void main(List<String> args) async {
  // TV 设备检测必须早于 AppInitializer：MobileManager 在初始化阶段就要按 TV
  // 锁横屏（晚于它的话 TvDeviceService 缓存仍是 null，电视会被当成手机放开
  // 四方向，之后任何一次竖屏恢复调用都能把电视转成竖屏且无法自愈）。
  // 通道调用前先初始化 binding（AppInitializer 内的 ensureInitialized 还没跑到）。
  debugPrint('[main] android=${PlatformUtils.isAndroid}');
  if (PlatformUtils.isAndroid) {
    WidgetsFlutterBinding.ensureInitialized();
    await TvDeviceService.init();
    debugPrint('[main] isTv=${TvDeviceService.isTv}');
  }

  await AppInitializer().initialize(args);

  HardwareKeyboard.instance.addHandler(_backKeyHandler);

  // TV 命中则走独立 TV UI 树（手机路径零影响）
  if (PlatformUtils.isAndroid && TvDeviceService.isTv) {
    debugPrint('[main] -> runApp(TvApp)');
    // 返回键去重：一次物理按压会同时产生「按键事件」与「平台 popRoute」两条
    // 路径，页面只处理前者。守卫必须在 runApp 前注册，才能先于 WidgetsApp
    // 的 didPopRoute 拿到 popRoute 机会。详见 TvBackGuard。
    WidgetsBinding.instance.addObserver(TvPopRouteGuard());
    runApp(
      EasyLocalization(
        supportedLocales: const [Locale('en'), Locale('zh')],
        path: 'assets/translations',
        fallbackLocale: const Locale('zh'),
        assetLoader: const RootBundleAssetLoader(),
        child: TvApp(),
      ),
    );
    return;
  }

  runApp(
    EasyLocalization(
      supportedLocales: const [Locale('en'), Locale('zh')],
      path: 'assets/translations',
      fallbackLocale: const Locale('zh'),
      assetLoader: const RootBundleAssetLoader(),
      child: MyApp(),
    ),
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  StreamSubscription<bool>? _wallpaperHandoffSub;
  @override
  void initState() {
    super.initState();
    unawaited(initGlobalPlayer().then((_) {
      // 视频壁纸与直播流不能共享解码器：播放期间挂起壁纸播放（引擎为准，
      // 与路由栈无关——房间退出/悬浮窗内直播仍在播）。
      _wallpaperHandoffSub = GlobalPlayerService.instance.playerManager.onPlaying.listen((playing) {
        unawaited(BackgroundController.to.setPlaybackActive(playing));
      });
    }));
    // Web 端动态加载内置苹方中文字体：canvaskit 渲染器不读系统字体，
    // Google Fonts CDN 又不可达，缺字会导致中文显示为方框。
    // 字体文件放在 web/fonts/ 下，只进 Web 部署产物、不占 APK 体积。
    if (PlatformUtils.isWeb) {
      unawaited(_loadWebFont());
    }
    // 观看统计先于快捷方式注册：快捷方式的数据源是观看时长 Top3 主播
    Get.put(WatchStatsService());
    Get.put(RecentRoomsService());
    // 桌面小组件数据（已开播热度前4直播间 + 已关注赛事前4），仅 Android
    if (!PlatformUtils.isWeb && PlatformUtils.isAndroid) Get.put(AppWidgetService());
    // 其他 App 分享链接直达直播间（仅 Android 原生侧有通道）
    if (!PlatformUtils.isWeb) Get.put(ShareIntentService());
    // 按直播间维度的礼物卡片屏蔽
    Get.put(RoomGiftBlockService());
    // 按直播间维度的视频遮挡块（模糊框）
    Get.put(VideoMaskService());
    // 局域网设备发现与互推同步（手机/平板；TV 端在 TvApp 自行注册）。
    // 只注册不 start：互推按需生效，打开互推对话框才启动发现/接收，
    // 关闭即 stop——App 待机零 socket、零后台流量。
    debugPrint('lan discovery: initState reached');
    if (!PlatformUtils.isWeb) {
      try {
        debugPrint('lan discovery: putting service');
        Get.put(LanDiscoveryService());
        LanSyncConfirm.register();
        debugPrint('lan discovery: init done');
      } catch (e) {
        debugPrint('lan discovery: init error: $e');
      }
    }
    // 冷启动后台预取赛事数据：延后几秒避开首页首屏的网络竞争，
    // 用户点击赛事标签时大概率已就绪，直接命中缓存秒开。
    // Web 端跳过：赛事/版本检查都是直连外部站点的请求，浏览器 CORS
    // 必然拦截，徒增无效连接与启动负载（恢复需后端代理，暂未实现）。
    if (!PlatformUtils.isWeb) {
      Future.delayed(const Duration(seconds: 5), () {
        unawaited(EsportsController.prefetch());
        // 初始化赛事提醒服务
        unawaited(EsportsReminderService().init());
        // 检查 gitee 上是否有新版本（弹窗提醒，可跳转项目主页）
        unawaited(UpdateChecker.check());
      });
    }
  }

  /// Web 端动态加载中文字体并在完成后刷新主题（MyTheme.loaded 在 Obx 作用域内读取）。
  Future<void> _loadWebFont() async {
    try {
      final bundle = NetworkAssetBundle(Uri.base.resolve(''));
      final byteData = await bundle.load('fonts/PingFangSC.ttf');
      final loader = FontLoader('WebSansSC')..addFont(Future.value(byteData));
      await loader.load();
      MyTheme.loaded.value = true;
    } catch (e) {
      debugPrint('Web font load failed: $e');
    }
  }

  Future<void> initGlobalPlayer() async {
    final String savedKey = SettingsService.to.player.videoPlayerKey.v;
    final String validKey = PlayerConsts.engines.containsKey(savedKey) ? savedKey : PlayerConsts.defaultKey;
    final PlayerEngine targetEngine = PlayerConsts.engines[validKey]!;
    final PlayerEngine defaultEngine;

    if (PlatformUtils.isDesktop || PlatformUtils.isWeb) {
      defaultEngine = PlayerEngine.mediaKit;
    } else {
      defaultEngine = targetEngine;
    }
    await GlobalPlayerService.instance.initialize(defaultEngine: defaultEngine);
  }

  @override
  void dispose() {
    unawaited(GlobalPlayerService.instance.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        return Obx(() {
          final themeColor = HexColor(SettingsService.to.theme.themeColorSwitch.v);
          final showSplashPage = SettingsService.to.app.showSplashPage.v;
          final currentFactor = SettingsService.to.font.textScaleFactor.v;

          ThemeData lightTheme;
          ThemeData darkTheme;

          if (SettingsService.to.theme.enableDynamicTheme.v && lightDynamic != null && darkDynamic != null) {
            lightTheme = MyTheme(colorScheme: lightDynamic.harmonized()).lightThemeData;
            darkTheme = MyTheme(colorScheme: darkDynamic.harmonized()).darkThemeData;
          } else {
            lightTheme = MyTheme(primaryColor: themeColor).lightThemeData;
            darkTheme = MyTheme(primaryColor: themeColor).darkThemeData;
          }

          // 壁纸由 AppBackgroundLayer 画在导航器之下：占据画布时页面
          // scaffold 底色透明（GetX 只在启动读 theme:，运行时切换要在这里重建）。
          final wallpaperOwnsCanvas = BackgroundController.to.occupiesCanvas.value;
          if (wallpaperOwnsCanvas) {
            lightTheme = lightTheme.copyWith(scaffoldBackgroundColor: Colors.transparent);
            darkTheme = darkTheme.copyWith(scaffoldBackgroundColor: Colors.transparent);
          }

          return GetMaterialApp(
            title: i18n('app_name'),
            debugShowCheckedModeBanner: false,
            themeMode: AppConsts.themeModes[SettingsService.to.theme.themeModeName.v]!,
            theme: lightTheme.copyWith(
              appBarTheme: const AppBarTheme(surfaceTintColor: Colors.transparent),
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: <TargetPlatform, PageTransitionsBuilder>{
                  TargetPlatform.android: ZoomPageTransitionsBuilder(),
                  TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
                },
              ),
            ),
            darkTheme: darkTheme.copyWith(
              appBarTheme: const AppBarTheme(surfaceTintColor: Colors.transparent),
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: <TargetPlatform, PageTransitionsBuilder>{
                  TargetPlatform.android: ZoomPageTransitionsBuilder(),
                  TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
                },
              ),
            ),
            locale: context.locale,
            navigatorObservers: [FlutterSmartDialog.observer, BackButtonObserver()],
            builder: FlutterSmartDialog.init(
              builder: (context, child) {
                final Widget resultWidget = child ?? const SizedBox.shrink();
                return MediaQuery(
                  data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(currentFactor)),
                  child: resultWidget,
                );
              },
            ),
            supportedLocales: context.supportedLocales,
            localizationsDelegates: context.localizationDelegates,
            initialRoute: showSplashPage ? RoutePath.kSplash : RoutePath.kInitial,
            defaultTransition: Transition.native,
            routingCallback: (routing) {
              if (routing != null) {
                RouteObserverController.to.updateRoute(routing.current);
              }
            },
            getPages: AppPages.routes,
          );
        });
      },
    );
  }
}
