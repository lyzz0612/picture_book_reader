import 'dart:async';

import 'package:flutter/material.dart';
import '../core/router.dart';
import '../models/book.dart';
import '../models/book_index_entry.dart';
import '../services/book_download_queue.dart';
import '../services/book_service.dart';
import '../widgets/book_card.dart';

/// 书架列表页（按模式过滤）
class BookshelfPage extends StatefulWidget {
  final BookMode mode;

  const BookshelfPage({super.key, required this.mode});

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage> {
  List<BookIndexEntry>? _entries;
  String? _error;

  /// 「未分类」筛选项的哨兵值
  static const String _uncategorized = '';

  /// 当前选中的分类原始值：null = 全部，[_uncategorized] = 未分类
  String? _selectedCategory;

  @override
  void initState() {
    super.initState();
    BookDownloadQueue.instance.version.addListener(_onDownloadProgress);
    _load();
  }

  @override
  void dispose() {
    BookDownloadQueue.instance.version.removeListener(_onDownloadProgress);
    super.dispose();
  }

  /// 静默下载完成一本，卡片从"云端"变成"可读"
  void _onDownloadProgress() {
    if (!mounted) return;
    _load(refreshRemote: false);
  }

  Future<void> _load({bool refreshRemote = true}) async {
    try {
      final all = await BookService.instance.loadIndex(
        refreshRemote: refreshRemote,
      );
      if (!mounted) return;
      setState(() {
        _entries = all.where((e) => e.mode == widget.mode).toList();
        _error = null;
        final selected = _selectedCategory;
        if (selected != null &&
            selected != _uncategorized &&
            !_availableCategories.contains(selected)) {
          _selectedCategory = null;
        }
      });
      if (refreshRemote) {
        BookDownloadQueue.instance.seed(_entries!);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  /// 当前可用的分类（依据实际数据动态生成，按原始值去重）
  List<String> get _availableCategories {
    final entries = _entries;
    if (entries == null) return const [];
    final set = <String>{};
    for (final e in entries) {
      final c = e.category;
      if (c != null) set.add(c);
    }
    // 旧枚举分类固定顺序在前，其余新分类名按字典序排在后面
    final known = <String>[
      for (final c in BookCategory.values)
        if (set.remove(c.name)) c.name,
    ];
    final rest = set.toList()..sort();
    return [...known, ...rest];
  }

  bool get _hasUncategorized =>
      _entries?.any((e) => e.category == null) ?? false;

  List<BookIndexEntry> get _filteredEntries {
    final entries = _entries;
    if (entries == null) return const [];
    final selected = _selectedCategory;
    if (selected == null) return entries;
    if (selected == _uncategorized) {
      return entries.where((e) => e.category == null).toList();
    }
    return entries.where((e) => e.category == selected).toList();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.mode == BookMode.textOnly ? '文字版' : '绘本版';
    return Scaffold(
      appBar: AppBar(title: Text('$title · 书架')),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(child: Text('加载失败: $_error'));
    }
    if (_entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final list = _filteredEntries;
    final showCategoryBar = _availableCategories.isNotEmpty;

    return Column(
      children: [
        if (showCategoryBar) _buildCategoryBar(),
        Expanded(
          child: list.isEmpty
              ? const Center(child: Text('该分类暂无书籍'))
              : GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    childAspectRatio: 0.7,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final e = list[i];
                    return BookCard(
                      title: e.title,
                      coverPath: e.coverPath.isEmpty ? null : e.coverPath,
                      estimatedMinutes: e.estimatedMinutes,
                      categoryLabel: categoryDisplayName(e.category),
                      needsDownload: e.origin == BookOrigin.remote,
                      hasUpdate: e.needsUpdate,
                      onDownload: () => _startDownload(e),
                      onUpdate: () => _startDownload(e),
                      downloadProgress:
                          BookDownloadQueue.instance.progressOf(e.id),
                      onTap: () => _openBook(e),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// 分类筛选条
  Widget _buildCategoryBar() {
    final cats = _availableCategories;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _categoryChip(
                label: '全部',
                selected: _selectedCategory == null,
                onTap: () {
                  setState(() => _selectedCategory = null);
                }),
            for (final c in cats) ...[
              const SizedBox(width: 8),
              _categoryChip(
                label: categoryDisplayName(c),
                selected: _selectedCategory == c,
                onTap: () => setState(() => _selectedCategory = c),
              ),
            ],
            if (_hasUncategorized) ...[
              const SizedBox(width: 8),
              _categoryChip(
                label: '未分类',
                selected: _selectedCategory == _uncategorized,
                onTap: () => setState(() => _selectedCategory = _uncategorized),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _categoryChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? Theme.of(context).colorScheme.primary : Colors.grey.shade200,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: selected ? Colors.white : Colors.black54,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openBook(BookIndexEntry e) async {
    // 远端书还没下载：点卡片只开始静默下载，不打开、不弹窗
    if (e.origin == BookOrigin.remote) {
      unawaited(_startDownload(e));
      return;
    }
    // 本地书（包括有新版本的旧书）直接打开；更新交给右上角图标
    try {
      final book = await BookService.instance.loadBook(e);
      if (!mounted) return;
      final route = e.mode == BookMode.textOnly
          ? AppRouter.textReader
          : AppRouter.pictureReader;
      Navigator.pushNamed(context, route, arguments: book);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('打开失败: $err')));
    }
  }

  /// 静默下载/更新一本书；进度由卡片自己监听，完成后不自动打开
  Future<void> _startDownload(BookIndexEntry entry) async {
    try {
      await BookDownloadQueue.instance.downloadNow(entry);
    } catch (_) {
      if (!mounted) return;
      // 失败可能已经把本地目录清掉，刷新一次让卡片回到可重试的状态
      await _load(refreshRemote: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('《${entry.title}》下载失败，点击图标重试')),
      );
    }
  }
}
