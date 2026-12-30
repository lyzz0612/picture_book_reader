import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/book_index_entry.dart';
import 'remote_book_service.dart';

/// 书架下载队列
///
/// - 每本书一个独立任务：手动点击立即开始，不抢占、不阻塞其它书
/// - 静默预取（未下载的新书）最多同时 3 本；手动任务不受这个上限限制
/// - 进度按书暴露给卡片；失败后任务移除，卡片图标可以再次点击重试
class BookDownloadQueue {
  BookDownloadQueue._();
  static final BookDownloadQueue instance = BookDownloadQueue._();

  static const int _maxSilentConcurrent = 3;

  final Map<String, _DownloadTask> _tasks = {};
  final Map<String, ValueNotifier<double?>> _progress = {};
  int _active = 0;

  /// 每完成一本自增，书架据此刷新列表
  final ValueNotifier<int> version = ValueNotifier<int>(0);

  /// 某本书的下载进度；null 表示当前没有在下载
  ValueListenable<double?> progressOf(String id) => _notifierOf(id);

  ValueNotifier<double?> _notifierOf(String id) =>
      _progress.putIfAbsent(id, () => ValueNotifier<double?>(null));

  /// 把远端未下载的新书排进静默队列
  ///
  /// 不处理 `needsUpdate`：更新由用户点卡片右上角的图标触发，
  /// 避免后台把旧版本直接覆盖掉。
  void seed(Iterable<BookIndexEntry> entries) {
    var added = false;
    for (final entry in entries) {
      if (entry.origin != BookOrigin.remote) continue;
      if (_tasks.containsKey(entry.id)) continue;
      _tasks[entry.id] = _DownloadTask(entry);
      added = true;
    }
    if (added) _pump();
  }

  /// 用户点击：立即开始（不受静默并发上限限制），返回该书的下载结果
  Future<void> downloadNow(BookIndexEntry entry) {
    final existing = _tasks[entry.id];
    if (existing != null) {
      existing.manual = true;
      if (!existing.started) _pump();
      return existing.completer.future;
    }
    final task = _DownloadTask(entry)..manual = true;
    _tasks[entry.id] = task;
    _pump();
    return task.completer.future;
  }

  void _pump() {
    final pending = _tasks.values.where((task) => !task.started).toList();
    for (final task in pending.where((task) => task.manual)) {
      _start(task);
    }
    for (final task in pending.where((task) => !task.manual)) {
      if (_active >= _maxSilentConcurrent) break;
      _start(task);
    }
  }

  void _start(_DownloadTask task) {
    task.started = true;
    _active++;
    final notifier = _notifierOf(task.entry.id);
    notifier.value = 0;
    final token = DownloadCancelToken();

    unawaited(() async {
      try {
        await RemoteBookService.instance.ensureCurrent(
          task.entry,
          cancelToken: token,
          onProgress: (received, total) {
            if (total > 0) {
              notifier.value = (received / total).clamp(0.0, 1.0).toDouble();
            }
          },
        );
        _finish(task);
        version.value++;
      } catch (err, stack) {
        _finish(task, err, stack);
      }
    }());
  }

  void _finish(_DownloadTask task, [Object? error, StackTrace? stack]) {
    _tasks.remove(task.entry.id);
    _active = _active > 0 ? _active - 1 : 0;
    _notifierOf(task.entry.id).value = null;

    if (error == null) {
      if (!task.completer.isCompleted) task.completer.complete();
    } else {
      debugPrint('[Books] 下载失败 ${task.entry.id}: $error');
      if (task.manual) {
        if (!task.completer.isCompleted) {
          task.completer.completeError(error, stack);
        }
      } else if (!task.completer.isCompleted) {
        // 静默预取没有等待方，正常结束避免产生未处理异常
        task.completer.complete();
      }
    }
    _pump();
  }
}

class _DownloadTask {
  _DownloadTask(this.entry);

  final BookIndexEntry entry;
  bool manual = false;
  bool started = false;
  final Completer<void> completer = Completer<void>();
}
