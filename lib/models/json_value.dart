/// 宽松的 JSON 字段读取
///
/// 索引与书目都来自外部（R2 / 本地缓存），字段可能缺失、为 null 或类型不符。
/// 这里统一退化成 null，让调用方决定怎么降级，避免 `json['x'] as String`
/// 在字段为 null 时抛 `type 'Null' is not a subtype of type 'String'`。
String? jsonString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? jsonInt(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool? jsonBool(Object? value) => value is bool ? value : null;

Map<String, dynamic>? jsonMap(Object? value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  return null;
}
