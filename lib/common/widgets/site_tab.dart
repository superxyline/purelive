import 'dart:async';

import 'package:flutter/services.dart';
import 'package:pure_live/common/index.dart';

/// 长按斗鱼页签：切换「过滤轮播」。
///
/// 开关只改设置项，列表控制器各自监听它并刷新；这里补震动和结果提示。
void toggleDouyuReplayFilter() {
  final hide = SettingsService.to.app.hideDouyuReplay;
  hide.v = !hide.v;
  unawaited(HapticFeedback.mediumImpact());
  ToastUtil.show(i18n(hide.v ? 'douyu_replay_filter_on' : 'douyu_replay_filter_off'));
}

/// 平台页签的手势外壳：斗鱼页签长按切换「过滤轮播」，其余平台原样返回。
///
/// 双击回顶部由路由外壳 [ToolBarScrollToTop] 统一处理，页签自己不用管。
class SiteTab extends StatelessWidget {
  const SiteTab({super.key, required this.siteId, required this.child});

  final String siteId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (siteId != Sites.douyuSite) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: toggleDouyuReplayFilter,
      child: child,
    );
  }
}
