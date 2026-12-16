import 'package:flutter/material.dart';

import 'book_image.dart';

/// 书籍卡片
class BookCard extends StatelessWidget {
  final String title;
  final String? coverPath; // assets 相对路径 / http URL / 本地绝对路径
  final int? estimatedMinutes; // 预计阅读时长（分钟），非空时在标题下方显示
  final String? categoryLabel; // 分类展示名，非空时在标题下方显示
  final bool needsDownload; // 远端未下载，展示云下载角标
  final VoidCallback onTap;

  const BookCard({
    super.key,
    required this.title,
    this.coverPath,
    this.estimatedMinutes,
    this.categoryLabel,
    this.needsDownload = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Card(
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildCover(),
                  if (needsDownload)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.cloud_download_outlined,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (categoryLabel != null) ...[
                    const SizedBox(height: 4),
                    _categoryBadge(label: categoryLabel!),
                  ],
                  if (estimatedMinutes != null) ...[
                    const SizedBox(height: 4),
                    _DurationBadge(minutes: estimatedMinutes!),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _DurationBadge({required int minutes}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.brown.shade100,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.schedule, size: 12, color: Colors.brown.shade600),
            const SizedBox(width: 2),
            Text(
              '$minutes 分钟',
              style: TextStyle(
                fontSize: 11,
                color: Colors.brown.shade700,
              ),
            ),
          ],
        ),
      );

  Widget _categoryBadge({required String label}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.blueGrey.shade50,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.label_outline,
              size: 12,
              color: Colors.blueGrey.shade500,
            ),
            const SizedBox(width: 2),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.blueGrey.shade700,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _buildCover() {
    return BookImage(
      path: coverPath,
      placeholder: _placeholder(),
    );
  }

  Widget _placeholder() => Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Colors.brown.shade200, Colors.brown.shade400],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: const Icon(Icons.auto_stories, size: 48, color: Colors.white70),
      );
}
