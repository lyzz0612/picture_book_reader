import 'dart:io';

import 'package:flutter/material.dart';

/// 统一解析书内图片路径：
/// - `http(s)://` → 网络图
/// - 以 `/` 开头的绝对路径 → 本地文件（导入的书）
/// - 其余 → 打包在 assets 里的内置图
ImageProvider bookImageProvider(String path) {
  if (path.startsWith('http://') || path.startsWith('https://')) {
    return NetworkImage(path);
  }
  if (path.startsWith('/')) {
    return FileImage(File(path));
  }
  return AssetImage('assets/$path');
}

class BookImage extends StatelessWidget {
  final String? path;
  final BoxFit fit;
  final Widget placeholder;

  const BookImage({
    super.key,
    required this.path,
    required this.placeholder,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final value = path;
    if (value == null || value.isEmpty) return placeholder;
    return Image(
      image: bookImageProvider(value),
      fit: fit,
      errorBuilder: (_, __, ___) => placeholder,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return placeholder;
      },
    );
  }
}
