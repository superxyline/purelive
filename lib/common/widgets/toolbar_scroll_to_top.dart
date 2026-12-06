import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 把滚动位置送回实际滚动起点；未挂载或已在顶部的位置不做处理，也不触发刷新。
void scrollPositionToTop(ScrollPosition position) {
  if (!position.hasContentDimensions || position.pixels == position.minScrollExtent) return;
  position.animateTo(
    position.minScrollExtent,
    duration: const Duration(milliseconds: 280),
    curve: Curves.easeOutCubic,
  );
}

/// 让控制器上的每个滚动位置回到顶部。
void scrollControllerToTop(ScrollController controller) {
  for (final position in controller.positions.toList()) {
    scrollPositionToTop(position);
  }
}

/// 旁听双击，不参与手势竞争：子组件自己的单击、长按、横向滑动照常响应。
class DoubleTapToTop extends StatefulWidget {
  const DoubleTapToTop({
    super.key,
    this.child,
    required this.onDoubleTap,
    this.behavior = HitTestBehavior.opaque,
  });

  final Widget? child;
  final VoidCallback onDoubleTap;

  /// 盖在别的控件上面时用 [HitTestBehavior.translucent]，触摸照常穿透。
  final HitTestBehavior behavior;

  @override
  State<DoubleTapToTop> createState() => _DoubleTapToTopState();
}

class _DoubleTapToTopState extends State<DoubleTapToTop> {
  final Set<int> _pointers = {};
  int? _activePointer;
  double _touchSlop = kTouchSlop;
  Offset? _downPosition;
  Duration? _downTime;
  Offset? _lastTapPosition;
  Duration? _lastTapTime;

  void _resetTaps() {
    _activePointer = null;
    _downPosition = null;
    _downTime = null;
    _lastTapPosition = null;
    _lastTapTime = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers.add(event.pointer);
    if (_pointers.length != 1 || event.buttons != kPrimaryButton) {
      _resetTaps();
      return;
    }
    _touchSlop = computeHitSlop(event.kind, MediaQuery.maybeOf(context)?.gestureSettings);
    _activePointer = event.pointer;
    _downPosition = event.position;
    _downTime = event.timeStamp;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointer == event.pointer && (event.position - _downPosition!).distance > _touchSlop) {
      _resetTaps();
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _pointers.remove(event.pointer);
    if (_activePointer != event.pointer) return;
    final downTime = _downTime!;
    final downPosition = _downPosition!;
    // 长按或移动过的不算点击，留给子组件自己的手势。
    if (event.timeStamp - downTime >= kLongPressTimeout ||
        (event.position - downPosition).distance > _touchSlop) {
      _resetTaps();
      return;
    }
    final lastTapTime = _lastTapTime;
    final lastTapPosition = _lastTapPosition;
    final interval = lastTapTime == null ? null : downTime - lastTapTime;
    final isDoubleTap =
        interval != null &&
        interval >= kDoubleTapMinTime &&
        interval <= kDoubleTapTimeout &&
        lastTapPosition != null &&
        (downPosition - lastTapPosition).distance <= kDoubleTapSlop;
    _activePointer = null;
    _downPosition = null;
    _downTime = null;
    if (isDoubleTap) {
      _resetTaps();
      widget.onDoubleTap();
    } else {
      _lastTapTime = event.timeStamp;
      _lastTapPosition = downPosition;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: widget.behavior,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: (event) {
        _pointers.remove(event.pointer);
        _resetTaps();
      },
      child: widget.child,
    );
  }
}

/// 路由页面的外壳：在工具栏（状态栏 + 标题行）上旁听双击，双击后让本页的主列表
/// 回到顶部。
///
/// 监听层不参与手势竞争，工具栏上的返回键、操作按钮、页签的单击/长按/横滑都照常
/// 响应。主列表按「本路由内可见的、面积最大的竖向滚动区域」自动识别，页面不用
/// 逐个接线。工具栏之外的页签栏（如 AppBar.bottom）自己包一层 [DoubleTapToTop]，
/// 回调里调 [scrollToTop]。
class ToolBarScrollToTop extends StatefulWidget {
  const ToolBarScrollToTop({super.key, required this.child});

  final Widget child;

  /// 让 [context] 所在页面的主列表回到顶部。
  static void scrollToTop(BuildContext context) {
    context.findAncestorStateOfType<_ToolBarScrollToTopState>()?._scrollToTop();
  }

  @override
  State<ToolBarScrollToTop> createState() => _ToolBarScrollToTopState();
}

class _ToolBarScrollToTopState extends State<ToolBarScrollToTop> {
  void _scrollToTop() {
    try {
      final main = _findMainScrollable();
      if (main == null) return;
      // NestedScrollView 之类内外两层共用主滚动控制器时，一起送回顶部才彻底。
      final primary = PrimaryScrollController.maybeOf(context);
      if (primary != null && primary.positions.contains(main.position)) {
        scrollControllerToTop(primary);
      } else {
        scrollPositionToTop(main.position);
      }
    } catch (_) {
      // 回顶部只是顺手的小功能，任何异常都不能波及页面本身的触摸响应。
    }
  }

  ScrollableState? _findMainScrollable() {
    final root = context.findRenderObject();
    if (root is! RenderBox || !root.attached || !root.hasSize) return null;
    final bounds = root.localToGlobal(Offset.zero) & root.size;
    if (bounds.isEmpty) return null;

    final scrollables = <ScrollableState>[];
    void visit(Element element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final scrollable = element.state as ScrollableState;
        // 横向的（页签栏、横滑列表、TabBarView）不是「回到顶部」的对象。
        if (axisDirectionToAxis(scrollable.axisDirection) == Axis.vertical) scrollables.add(scrollable);
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);

    ScrollableState? best;
    var bestArea = 0.0;
    for (final scrollable in scrollables) {
      // Scrollable 下面第一个渲染对象是它的 Listener：触摸滚动内容时一定在命中路径上。
      final render = scrollable.context.findRenderObject();
      if (render is! RenderBox || !render.attached || !render.hasSize) continue;
      final visible = (render.localToGlobal(Offset.zero) & render.size).intersect(bounds);
      if (visible.isEmpty || !_isVisibleAt(render, visible)) continue;
      final area = visible.width * visible.height;
      if (area > bestArea) {
        bestArea = area;
        best = scrollable;
      }
    }
    return best;
  }

  /// 在可见区域内取几个点做命中测试：未显示的页签、被浮层盖住的滚动区域都命中不到。
  bool _isVisibleAt(RenderObject target, Rect visible) {
    final viewId = View.of(context).viewId;
    final edge = 24.0.clamp(0.0, visible.height / 2).toDouble();
    final probes = [
      visible.center,
      Offset(visible.center.dx, visible.top + edge),
      Offset(visible.center.dx, visible.bottom - edge),
    ];
    for (final probe in probes) {
      final result = HitTestResult();
      RendererBinding.instance.hitTestInView(result, probe, viewId);
      if (result.path.any((entry) => entry.target == target)) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: MediaQuery.paddingOf(context).top + kToolbarHeight,
          child: DoubleTapToTop(behavior: HitTestBehavior.translucent, onDoubleTap: _scrollToTop),
        ),
      ],
    );
  }
}
