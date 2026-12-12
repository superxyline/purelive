import 'dart:async';

import 'package:pure_live/common/index.dart';
import 'package:pure_live/common/base/base_controller.dart';

abstract class BasePageScrollAndStateBone<T> extends BaseController {
  final ScrollController scrollController = createPureLiveScrollController();
  final EasyRefreshController easyRefreshController = EasyRefreshController(
    controlFinishRefresh: true,
    controlFinishLoad: true,
  );

  /// 桌面宽窗用分页按钮，移动端用无限滚动（对齐上游 v3.1.19）。
  bool get usesDesktopPagination => _lastIsDesktop ?? (Get.width > 680 && !PlatformUtils.isMobile);

  int currentPage = 1;
  final pageSize = 20.obs;
  final canLoadMore = false.obs;
  final list = <T>[].obs;
  final totalCount = Rxn<int>();

  /// 加载代次：refreshData 递增。在途加载在 await 回来后若发现代次已变，
  /// 必须丢弃结果——否则会与新一轮的数据叠加成「同一页出现两次」。
  int _loadGeneration = 0;

  /// 当前持有加载占位的代次；-1 表示没有在途加载。
  int _loadingGeneration = -1;

  int get loadGeneration => _loadGeneration;

  /// 同一代次内是否有加载在途（loadMoreData 用它决定是否要丢弃本次触发）。
  bool get hasLoadInFlight => _loadingGeneration == _loadGeneration;

  bool isStaleLoad(int generation) => generation != _loadGeneration;

  /// 同步占位：同一代次只允许一个在途 loadData。
  ///
  /// **必须在任何 await 之前调用。** 原实现只靠 `if (loadding.value) return`
  /// 做入口检查，而 `loadding` 要等 `await checkNetworkBeforeRequest()` 之后才置位，
  /// 于是两次紧挨着的 refreshData（页面 initState 一次 + 首次布局通知一次）能同时
  /// 通过检查、各自拉一页并各追加一次，表现为「第一页内容出现两次」。
  bool beginLoad() {
    if (_loadingGeneration == _loadGeneration) return false;
    _loadingGeneration = _loadGeneration;
    return true;
  }

  /// 收尾：只有仍持有占位的那一代才复位标志，避免误清新一轮的 loadding。
  void endLoad(int generation) {
    if (_loadingGeneration != generation) return;
    _loadingGeneration = -1;
    loadding.value = false;
    pageLoadding.value = false;
  }

  /// refreshData 入口调用：作废所有在途加载并释放占位，让新一轮可以立即开始。
  void invalidateLoads() {
    _loadGeneration++;
    _loadingGeneration = -1;
  }

  final showBackToTop = false.obs;
  final showBackToBottom = true.obs;

  bool? _lastIsDesktop;

  BasePageScrollAndStateBone() {
    scrollController.addListener(_scrollListener);
  }
  void checkAndNotifyLayoutChange(bool isDesktop) {
    if (_lastIsDesktop == isDesktop) return;
    _lastIsDesktop = isDesktop;

    // 换算当前首项下标必须用【切换前】的页大小：原实现硬编码 20，
    // 桌面从 20 切到 80 时首项下标算错，currentPage 跟着偏，跨断点后会
    // 少显示或重复显示一整段。
    final int previousPageSize = pageSize.value;

    if (isDesktop) {
      pageSize.value = SettingsService.to.page.defaultPageSize.v;
      final int currentFirstItemIndex = (currentPage - 1) * previousPageSize;
      currentPage = (currentFirstItemIndex ~/ pageSize.value) + 1;
      scheduleMicrotask(() => refreshData());
    } else {
      pageSize.value = 20;
      currentPage = 1;
      scheduleMicrotask(() => refreshData());
    }
  }

  void _scrollListener() {
    if (!scrollController.hasClients) return;
    final offset = scrollController.offset;
    final position = scrollController.position;
    final maxScroll = position.maxScrollExtent;

    if (offset > 400 && !showBackToTop.value) {
      showBackToTop.value = true;
    } else if (offset <= 400 && showBackToTop.value) {
      showBackToTop.value = false;
    }

    if (position.atEdge && offset > 0) {
      showBackToBottom.value = false;
    } else {
      if (maxScroll - offset > 400) {
        if (!showBackToBottom.value) showBackToBottom.value = true;
      } else {
        if (showBackToBottom.value) showBackToBottom.value = false;
      }
    }
  }

  @override
  void onClose() {
    scrollController.removeListener(_scrollListener);
    scrollController.dispose();
    easyRefreshController.dispose();
    super.onClose();
  }

  void scrollToTopImmediate() {
    if (scrollController.hasClients) {
      scrollController.jumpTo(0);
    }
  }

  void finishRefreshControllers(IndicatorResult result) {
    // 🔴 桌面/平板不得跳过：EasyRefreshController(controlFinishLoad: true)
    // 要求显式 finishLoad，跳过则上拉 footer 永转（"正在刷新"卡死）。
    // 旧桌面切片翻页模式下靠该跳过+瞬间完成掩盖，统一追加模式后必须复位。
    easyRefreshController.finishRefresh(
      result == IndicatorResult.fail ? IndicatorResult.fail : IndicatorResult.success,
    );
    easyRefreshController.finishLoad(result);
  }

  void scrollToBottom() {
    if (!scrollController.hasClients) return;
    final distance = (scrollController.position.maxScrollExtent - scrollController.offset).abs();
    scrollController.animateTo(
      scrollController.position.maxScrollExtent,
      duration: _scrollAnimationDuration(distance),
      curve: Curves.easeOutCubic,
    );
  }

  void scrollToTopOrRefresh() {
    if (!scrollController.hasClients) return;
    if (scrollController.offset > 0) {
      scrollController.animateTo(
        0,
        duration: _scrollAnimationDuration(scrollController.offset),
        curve: Curves.easeOutCubic,
      );
    } else {
      if (_lastIsDesktop ?? Get.width > 680) {
        refreshData();
      } else {
        easyRefreshController.callRefresh();
      }
    }
  }

  Duration _scrollAnimationDuration(double distance) {
    return Duration(milliseconds: (180 + distance / 8).round().clamp(220, 520));
  }

  Future<void> loadMoreData() async {
    // 平板/桌面与手机统一为"无限往下追加"：不再走桌面切片翻页（上拉换一批
    // 且翻到无更多数据时 footer 卡死），各控制器 loadData 内部负责追加语义。
    //
    // 在途加载未收尾时直接丢弃本次触发：既不能 currentPage++（会跳过一页），
    // 也不能再进 loadData（会与在途那次并发，追加出重复数据）。在途那次收尾时
    // 会调用 finishRefreshControllers，footer 不会卡住。
    if (hasLoadInFlight) return;
    currentPage++;
    await loadData();
  }

  Future<void> loadData();
  Future<void> refreshData();
  Future<void> goToPage(int page);
  void setPageSize(int? newSize);
}
