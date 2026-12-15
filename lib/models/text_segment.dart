import 'json_value.dart';

/// 文字段
class TextSegment {
  final String id;
  final String text; // 文字内容
  final int? durationHint; // 预计朗读时长（秒），用于自动切换提示

  const TextSegment({
    required this.id,
    required this.text,
    this.durationHint,
  });

  /// 解析一段文字；没有可用正文时返回 null（调用方跳过该段）
  static TextSegment? tryFromJson(
    Map<String, dynamic> json, {
    String fallbackId = 's1',
  }) {
    final text = json['text'];
    if (text is! String || text.trim().isEmpty) return null;
    return TextSegment(
      id: jsonString(json['id']) ?? fallbackId,
      text: text,
      durationHint: jsonInt(json['durationHint']),
    );
  }
}
