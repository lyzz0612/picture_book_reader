import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../models/book.dart';
import '../models/page.dart' as model;
import '../widgets/book_image.dart';
import '../widgets/text_segment_view.dart';

class PictureReaderPage extends StatefulWidget {
  final Book book;

  const PictureReaderPage({super.key, required this.book});

  @override
  State<PictureReaderPage> createState() => _PictureReaderPageState();
}

class _PictureReaderPageState extends State<PictureReaderPage> {
  /// 双栏「书页」布局的最小宽度：宽度够（平板、横屏）时左图右文
  static const double _spreadMinWidth = 720;

  /// 单栏时字幕最多占用的页面高度比例
  static const double _captionMaxHeightRatio = 0.45;

  int _pageIndex = 0;
  int _segmentIndex = 0;
  // 切换方向：1 = 前进（下一段/下一页），-1 = 后退（上一段/上一页）
  int _segmentDirection = 1;
  int _pageDirection = 1;

  model.Page get _currentPage => widget.book.pages[_pageIndex];
  bool get _isFirstPage => _pageIndex == 0;
  bool get _isLastPage => _pageIndex == widget.book.pages.length - 1;
  bool get _hasSegments => _currentPage.segments.isNotEmpty;
  bool get _isFirstSegment => _segmentIndex <= 0;
  bool get _isLastSegment =>
      !_hasSegments || _segmentIndex >= _currentPage.segments.length - 1;

  void _nextSegment() {
    if (_hasSegments && !_isLastSegment) {
      setState(() {
        _segmentDirection = 1;
        _segmentIndex++;
      });
    }
  }

  void _prevSegment() {
    if (_hasSegments && !_isFirstSegment) {
      setState(() {
        _segmentDirection = -1;
        _segmentIndex--;
      });
    }
  }

  void _nextPage() {
    if (!_isLastPage) {
      setState(() {
        _pageDirection = 1;
        _segmentDirection = 1;
        _pageIndex++;
        _segmentIndex = 0;
      });
    } else {
      _finish();
    }
  }

  void _prevPage() {
    if (!_isFirstPage) {
      setState(() {
        _pageDirection = -1;
        _segmentDirection = 1;
        _pageIndex--;
        _segmentIndex = 0;
      });
    }
  }

  void _finish() {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('阅读完成'),
        content: Text('《${widget.book.title}》已经读完啦'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('返回书架'),
          ),
        ],
      ),
    ).then((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.book.pages.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.book.title)),
        body: const Center(child: Text('本书暂无内容')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.book.title),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: Text('${_pageIndex + 1}/${widget.book.pages.length}',
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
        ],
      ),
      body: _buildContent(),
    );
  }

  /// 翻页/换段的横向滑动
  ///
  /// [AnimatedSwitcher] 会把同一个 transitionBuilder 同时套在「新进」和
  /// 「旧出」两个 child 上，之前在里面又反向套了一层 [SlideTransition]，
  /// 两层位移叠加：动画走完时进入的 child 仍带着 -1 倍自身宽度的位移，
  /// 整页被推到屏幕外，只在边缘露出一点，滑动时新旧两页交错掠过。
  /// 这里只保留一层位移，并按该 child 自己的动画状态区分进出：
  /// - 进入（forward）：从 [direction] 一侧滑回原位；
  /// - 离开（reverse）：从原位滑向 -[direction] 一侧。
  Widget _slideSwitcher(Widget child, Animation<double> animation, int direction) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final sign = animation.status == AnimationStatus.reverse
            ? -direction
            : direction;
        return FractionalTranslation(
          translation: Offset(sign * (1 - animation.value), 0),
          child: child,
        );
      },
    );
  }

  Widget _buildContent() {
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth >= _spreadMinWidth) {
        return _buildSpread();
      }
      return _buildStacked(constraints);
    });
  }

  /// 手机竖屏：插画在上方（落在页面中间偏上），字幕在下方单独占位，互不遮挡
  Widget _buildStacked(BoxConstraints constraints) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: const Alignment(0, -0.12),
            child: _buildImagePane(),
          ),
        ),
        if (_hasSegments)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragEnd: _onSegmentDragEnd,
            child: Container(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * _captionMaxHeightRatio,
              ),
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
              decoration: BoxDecoration(
                color: AppTheme.readerPaper,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.12),
                    blurRadius: 16,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: SingleChildScrollView(child: _buildCaption()),
            ),
          ),
      ],
    );
  }

  /// 平板（宽度充足）：书页形式，左侧插画、右侧正文
  Widget _buildSpread() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.readerPaper,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.10),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 11,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ColoredBox(
                      // 与 storybloom 绘本页图片槽同色：纸色上叠 7% 墨色
                      color: AppTheme.readerInk.withOpacity(0.07),
                      child: _buildImagePane(),
                    ),
                  ),
                ),
                const SizedBox(width: 28),
                Expanded(
                  flex: 9,
                  child: _hasSegments
                      ? GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onHorizontalDragEnd: _onSegmentDragEnd,
                          child: LayoutBuilder(builder: (context, box) {
                            return SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 16),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: box.maxHeight - 32,
                                ),
                                child: Center(child: _buildCaption()),
                              ),
                            );
                          }),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onPageDragEnd(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v < -100) {
      _nextPage();
    } else if (v > 100) {
      _prevPage();
    }
  }

  void _onSegmentDragEnd(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v < -100) {
      _nextSegment();
    } else if (v > 100) {
      _prevSegment();
    }
  }

  /// 插画：左右滑动翻页；等比铺满可用宽度，不裁切画面
  Widget _buildImagePane() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: _onPageDragEnd,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, anim) =>
            _slideSwitcher(child, anim, _pageDirection),
        child: KeyedSubtree(
          key: ValueKey(_currentPage.id),
          child: SizedBox(
            width: double.infinity,
            child: _currentPage.imagePath != null
                ? BookImage(
                    path: _currentPage.imagePath,
                    fit: BoxFit.contain,
                    placeholder: Container(color: Colors.grey.shade300),
                  )
                : Container(color: Colors.grey.shade200),
          ),
        ),
      ),
    );
  }

  /// 字幕：当前文字段 + 进度行
  Widget _buildCaption() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) =>
              _slideSwitcher(child, anim, _segmentDirection),
          child: TextSegmentView(
            key: ValueKey('${_currentPage.id}-$_segmentIndex'),
            segment: _currentPage.segments[_segmentIndex],
            state: SegmentState.current,
            textStyle: AppTheme.readerCaptionStyle,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              '文字 ${_segmentIndex + 1}/${_currentPage.segments.length} · 图片 ${_pageIndex + 1}/${widget.book.pages.length}',
              style: const TextStyle(
                color: AppTheme.readerInkMuted,
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const Spacer(),
            if (_currentPage.segments.length > 1)
              const Icon(
                Icons.swap_horiz,
                size: 14,
                color: AppTheme.readerInkMuted,
              ),
          ],
        ),
      ],
    );
  }
}
