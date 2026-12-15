import 'package:flutter/material.dart';
import '../models/text_segment.dart';

/// 文字段渲染状态
enum SegmentState {
  unread, // 未读
  current, // 当前（高亮）
  read, // 已读（灰化）
}

/// 文字段渲染组件
class TextSegmentView extends StatelessWidget {
  final TextSegment segment;
  final SegmentState state;

  /// 覆盖默认排版；绘本版底部字幕传入纸面正文样式，文字阅读页保持默认
  final TextStyle? textStyle;

  /// 正文对齐方式
  final TextAlign textAlign;

  const TextSegmentView({
    super.key,
    required this.segment,
    required this.state,
    this.textStyle,
    this.textAlign = TextAlign.start,
  });

  @override
  Widget build(BuildContext context) {
    final (color, weight) = switch (state) {
      SegmentState.current => (Colors.white, FontWeight.w600),
      SegmentState.read => (Colors.white54, FontWeight.normal),
      SegmentState.unread => (Colors.white38, FontWeight.normal),
    };
    return AnimatedDefaultTextStyle(
      duration: const Duration(milliseconds: 200),
      textAlign: textAlign,
      style: textStyle ??
          TextStyle(
            fontSize: 18,
            height: 1.6,
            color: color,
            fontWeight: weight,
          ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(segment.text),
      ),
    );
  }
}
