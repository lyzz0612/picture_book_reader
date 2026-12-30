import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'book_image.dart';

/// 书籍卡片
class BookCard extends StatelessWidget {
  final String title;
  final String? coverPath; // assets 相对路径 / http URL / 本地绝对路径
  final int? estimatedMinutes; // 预计阅读时长（分钟），非空时在标题下方显示
  final String? categoryLabel; // 分类展示名，非空时在标题下方显示
  final bool needsDownload; // 远端未下载
  final bool hasUpdate; // 本地版本落后于索引
  final VoidCallback? onDownload;
  final VoidCallback? onUpdate;

  /// 当前书籍的下载进度；null 表示没有在下载
  final ValueListenable<double?> downloadProgress;
  final VoidCallback onTap;

  const BookCard({
    super.key,
    required this.title,
    this.coverPath,
    this.estimatedMinutes,
    this.categoryLabel,
    this.needsDownload = false,
    this.hasUpdate = false,
    this.onDownload,
    this.onUpdate,
    required this.downloadProgress,
    required this.onTap,
  })  : assert(!needsDownload || onDownload != null),
        assert(!hasUpdate || onUpdate != null);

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
                  Positioned.fill(
                    child: ValueListenableBuilder<double?>(
                      valueListenable: downloadProgress,
                      builder: (context, progress, _) {
                        if (progress != null) {
                          return _downloadingOverlay(progress);
                        }
                        return _cornerAction(context);
                      },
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

  /// 未下载 / 有更新共用的右上角胶囊，仅图标和文案不同
  Widget _cornerAction(BuildContext context) {
    if (!hasUpdate && !needsDownload) return const SizedBox.shrink();

    final colors = Theme.of(context).colorScheme;
    final isUpdate = hasUpdate;
    final icon = isUpdate
        ? Icons.system_update_alt
        : Icons.cloud_download_outlined;
    final label = isUpdate ? '更新' : '下载';
    final onTap = isUpdate ? onUpdate : onDownload;
    final tooltip = isUpdate ? '有新版本，点击更新' : '点击下载';

    return Align(
      alignment: Alignment.topRight,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: colors.primary,
            borderRadius: BorderRadius.circular(18),
            elevation: 2,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: onTap,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 20, color: colors.onPrimary),
                    const SizedBox(width: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.onPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 下载中直接盖在封面上，不弹窗
  Widget _downloadingOverlay(double progress) {
    final value = progress <= 0 ? null : progress.clamp(0.0, 1.0).toDouble();
    return AbsorbPointer(
      child: ColoredBox(
        color: Colors.black.withOpacity(0.45),
        child: Center(
          child: SizedBox(
            width: 48,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: CircularProgressIndicator(
                    value: value,
                    strokeWidth: 3,
                    backgroundColor: Colors.white24,
                    valueColor:
                        const AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                ),
                Text(
                  '${(progress * 100).clamp(0, 100).round()}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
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
