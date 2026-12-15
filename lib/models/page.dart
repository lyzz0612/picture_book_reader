import 'json_value.dart';
import 'text_segment.dart';

/// 页面（绘本版：一张图 + 多段文字；文字版：纯多段文字）
class Page {
  final String id;
  final String? imagePath; // 图片路径（文字版为 null）
  final List<TextSegment> segments; // 文字段列表

  const Page({
    required this.id,
    this.imagePath,
    required this.segments,
  });

  /// [index] 用于在书页缺少 id 时生成稳定兜底 id（`p1`、`p2`…）
  factory Page.fromJson(Map<String, dynamic> json, {int index = 0}) {
    final segments = <TextSegment>[];
    final rawSegments = json['segments'];
    if (rawSegments is List) {
      for (var i = 0; i < rawSegments.length; i++) {
        final raw = jsonMap(rawSegments[i]);
        if (raw == null) continue;
        final segment = TextSegment.tryFromJson(raw, fallbackId: 's${i + 1}');
        if (segment != null) segments.add(segment);
      }
    }
    return Page(
      id: jsonString(json['id']) ?? 'p${index + 1}',
      imagePath: jsonString(json['imagePath']),
      segments: segments,
    );
  }
}
