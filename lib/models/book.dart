import 'json_value.dart';
import 'page.dart';

/// 阅读模式
enum BookMode {
  textOnly, // 文字版
  pictureBook; // 绘本版

  static BookMode? tryFromString(String? s) {
    switch (s) {
      case 'textOnly':
        return BookMode.textOnly;
      case 'pictureBook':
        return BookMode.pictureBook;
      default:
        return null;
    }
  }
}

/// 旧版文字版内置书的固定分类
///
/// 新数据里的 `category` 已经是分类名字符串，不再限制在这几个值里；
/// 这里保留枚举只为把旧索引/旧 meta 里的英文 key 映射成中文展示名。
enum BookCategory {
  animal, // 动物拟人
  chineseFable, // 国产寓言
  foreignFable, // 国外寓言
  idiom, // 成语故事
  lifeHabit, // 生活习惯
  sceneExperience; // 场景体验

  static BookCategory? tryFromString(String? s) {
    switch (s) {
      case 'animal':
        return BookCategory.animal;
      case 'chineseFable':
        return BookCategory.chineseFable;
      case 'foreignFable':
        return BookCategory.foreignFable;
      case 'idiom':
        return BookCategory.idiom;
      case 'lifeHabit':
        return BookCategory.lifeHabit;
      case 'sceneExperience':
        return BookCategory.sceneExperience;
      default:
        return null;
    }
  }

  /// 中文展示名
  String get label => switch (this) {
        BookCategory.animal => '动物拟人',
        BookCategory.chineseFable => '国产寓言',
        BookCategory.foreignFable => '国外寓言',
        BookCategory.idiom => '成语故事',
        BookCategory.lifeHabit => '生活习惯',
        BookCategory.sceneExperience => '场景体验',
      };
}

/// 分类展示名：旧枚举 key 转中文，新分类名原样展示，未分类统一叫「未分类」
String categoryDisplayName(String? category) {
  final value = jsonString(category);
  if (value == null) return '未分类';
  return BookCategory.tryFromString(value)?.label ?? value;
}

/// 绘本
class Book {
  final String id; // 唯一标识
  final String title; // 绘本标题
  final String coverPath; // 封面图片路径（assets 内相对路径，文字版可为空）
  final BookMode mode; // 模式：textOnly / pictureBook
  final List<Page> pages; // 页面列表
  final int? estimatedMinutes; // 预计阅读时长（分钟）
  final String? category; // 分类名（单值），null 表示未分类

  const Book({
    required this.id,
    required this.title,
    required this.coverPath,
    required this.mode,
    required this.pages,
    this.estimatedMinutes,
    this.category,
  });

  /// 读物JSON 解析：字段缺失时尽量降级（封面为空、页/段为空）而不是抛异常
  factory Book.fromJson(Map<String, dynamic> json) {
    final pages = <Page>[];
    final rawPages = json['pages'];
    if (rawPages is List) {
      for (var i = 0; i < rawPages.length; i++) {
        final raw = jsonMap(rawPages[i]);
        if (raw == null) continue;
        pages.add(Page.fromJson(raw, index: i));
      }
    }
    final mode = BookMode.tryFromString(jsonString(json['mode'])) ??
        (pages.any((page) => page.imagePath != null)
            ? BookMode.pictureBook
            : BookMode.textOnly);
    return Book(
      id: jsonString(json['id']) ?? '',
      title: jsonString(json['title']) ?? '未命名',
      coverPath: jsonString(json['coverPath']) ?? '',
      mode: mode,
      pages: pages,
      estimatedMinutes: jsonInt(json['estimatedMinutes']),
      category: jsonString(json['category']),
    );
  }
}
