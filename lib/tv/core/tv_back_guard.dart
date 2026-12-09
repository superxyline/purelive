import 'package:flutter/widgets.dart';

/// TV 返回键去重守卫。
///
/// 一次物理按压在 Android TV 上会同时产生两条互相独立的路径：
///   ① 按键事件：KEYCODE_BACK → Flutter 键盘管线 → Focus.onKeyEvent /
///      HardwareKeyboard handler；
///   ② 平台 popRoute：Activity.onBackPressed → NavigationChannel.popRoute
///      → WidgetsBinding.handlePopRoute → Navigator.maybePop。
///
/// 各 TV 页面精心写的分级返回（播放页收 UI → 关信息卡 → 退房、主页 2 秒
/// 连按才退出、搜索页先收键盘）全部只挂在 ① 上，② 会绕过它们再弹一层——
/// 表现就是「按一次返回退两层 / 直接从直播间跳回关注列表」。
/// 旧代码在播放页做的 250ms 防抖只覆盖 ①，挡不住 ②，所以问题一直存在。
///
/// 方案：页面消费完 ① 之后调用 [markKeyBack]，由全局 [TvPopRouteGuard]
/// 在 [window] 时间内吞掉紧随其后的 ②。页面没有消费按键时不会打标记，
/// ② 照常生效——弹窗、以及本身不处理按键、只靠系统返回的页面都不受影响。
class TvBackGuard {
  TvBackGuard._();

  /// ① 与 ② 的最大间隔。远大于实测的同一次按压间隔（<100ms），
  /// 又远小于用户刻意连按的间隔。
  static const Duration window = Duration(milliseconds: 400);

  static DateTime _lastKeyBackAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 页面处理完按键路径的返回后调用。
  static void markKeyBack() => _lastKeyBackAt = DateTime.now();

  /// 平台 popRoute 到达时调用：刚处理过按键路径 → 吞掉这次 popRoute。
  static bool shouldSwallowPopRoute() {
    final now = DateTime.now();
    if (now.difference(_lastKeyBackAt) >= window) return false;
    // 一次按压只吞一次：清零后，下一条独立的 popRoute 不受影响。
    _lastKeyBackAt = DateTime.fromMillisecondsSinceEpoch(0);
    return true;
  }
}

/// 全局 popRoute 守卫。
///
/// 必须在 `runApp` 之前注册：`WidgetsBinding.handlePopRoute` 按 observer 的
/// 注册顺序遍历并返回第一个 true，本 observer 早于 WidgetsApp 注册才能先于
/// Navigator 拿到机会。
class TvPopRouteGuard extends WidgetsBindingObserver {
  @override
  Future<bool> didPopRoute() async => TvBackGuard.shouldSwallowPopRoute();
}
