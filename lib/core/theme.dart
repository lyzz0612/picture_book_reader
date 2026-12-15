import 'package:flutter/material.dart';

/// 应用主题
class AppTheme {
  AppTheme._();

  // 绘本版阅读页底部字幕：取值对齐 storybloom 绘本页文字区
  // （纸色 #faf7ef / 墨色 #3b322c、正文行高 1.75、页边距约 6.8% 页宽）。

  /// 字幕区纸面底色
  static const Color readerPaper = Color(0xFFFAF7EF);

  /// 正文字色（对纸色对比度约 11.7:1）
  static const Color readerInk = Color(0xFF3B322C);

  /// 辅助信息（阅读进度、页码）颜色
  static const Color readerInkMuted = Color(0xFF6B5D4E);

  /// 正文样式，对齐方式由调用方指定
  static const TextStyle readerCaptionStyle = TextStyle(
    fontSize: 17,
    height: 1.75,
    color: readerInk,
    fontWeight: FontWeight.w400,
  );

  static ThemeData get light => ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8D6E63),
          brightness: Brightness.light,
        ),
        fontFamily: 'PingFang SC',
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          elevation: 0,
        ),
      );

  static ThemeData get dark => ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8D6E63),
          brightness: Brightness.dark,
        ),
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          elevation: 0,
        ),
      );
}
