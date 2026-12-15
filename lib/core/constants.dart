/// 全局常量
class AppConstants {
  AppConstants._();

  /// CDN 版本清单 URL
  ///
  /// 配置优先级（从高到低）：
  /// 1. 运行时参数：`flutter run --dart-define=APP_MANIFEST_URL=https://xxx/manifest.json`
  /// 2. 环境变量：运行前设置 `export APP_MANIFEST_URL=https://xxx/manifest.json`
  /// 3. 默认值：下面的 defaultValue
  static const String manifestUrl = String.fromEnvironment(
    'APP_MANIFEST_URL',
    defaultValue: 'https://r2.skyup.top/picture-book/manifest.json',
  );

  /// 版本清单请求超时
  static const Duration manifestTimeout = Duration(seconds: 10);

  /// R2 上的书库索引 URL
  ///
  /// 索引由 `worker/` 扫描书库根目录下的两个子目录生成：
  /// - `<书库根>/text-books/<id>/book.json` 文本故事（文字版条目）
  /// - `<书库根>/pictures/<id>/book.json`   绘本（绘本版条目）
  /// 索引本身固定在书库根（`picture-book/books/index.json`）；App 每次进书架都会拉取。
  /// 目录变化时，这个 URL、Worker 的 DIRECTORY 和 R2 事件前缀要一起改。
  static const String booksIndexUrl = String.fromEnvironment(
    'BOOKS_INDEX_URL',
    defaultValue: 'https://r2.skyup.top/picture-book/books/index.json',
  );

  /// 书架索引请求超时
  static const Duration booksIndexTimeout = Duration(seconds: 10);

  /// 单本书下载体积上限，防止异常包撑爆存储
  static const int maxBookPackageBytes = 80 * 1024 * 1024;
}
