import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:picture_book_reader/models/book.dart';
import 'package:picture_book_reader/models/book_index_entry.dart';
import 'package:picture_book_reader/services/remote_book_service.dart';

/// 本地 HTTP 书库，按 [version] 返回不同正文与图片，模拟 StoryBloom 覆盖发布
class _BookServer {
  late HttpServer _server;
  String version = 'v1';
  int requests = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      requests += 1;
      final response = request.response;
      final path = request.uri.path;
      if (path.endsWith('/book.json')) {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'id': 'book-1',
            'title': '测试绘本',
            'cover': 'cover.webp',
            'pages': [
              {
                'page': 1,
                'text': '第$version版正文',
                'image': 'page-01.webp',
              },
            ],
          }),
        );
      } else if (path.endsWith('/cover.webp')) {
        response.headers.contentType = ContentType('image', 'webp');
        response.add(_bytes(version == 'v1' ? 10 : 20));
      } else if (path.endsWith('/page-01.webp')) {
        response.headers.contentType = ContentType('image', 'webp');
        response.add(_pageBytes(version));
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);

  static List<int> _bytes(int seed) =>
      List<int>.generate(16, (index) => seed + index);

  static List<int> _pageBytes(String version) =>
      _bytes(version == 'v1' ? 1 : 2);
}

BookIndexEntry _entry(String baseUrl, {String? updatedAt}) {
  return BookIndexEntry(
    id: 'book-1',
    title: '测试绘本',
    mode: BookMode.pictureBook,
    origin: BookOrigin.remote,
    coverPath: '$baseUrl/pictures/book-1/cover.webp',
    bookUrl: '$baseUrl/pictures/book-1/book.json',
    updatedAt: updatedAt,
    estimatedMinutes: 3,
  );
}

Map<String, dynamic> _readMeta(Directory root) {
  final file = File('${root.path}/book-1/meta.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

Map<String, dynamic> _firstPage(Map<String, dynamic> meta) {
  return (meta['pages'] as List).first as Map<String, dynamic>;
}

bool _usesVersionDir(String imagePath, String version) {
  return imagePath.replaceAll('\\', '/').contains('/images/$version/');
}

void main() {
  late Directory root;
  late _BookServer server;
  late RemoteBookService service;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pbr_version_test_');
    server = _BookServer();
    await server.start();
    service = RemoteBookService.forTesting(rootDir: root);
  });

  tearDown(() async {
    await server.stop();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('索引版本变化时重新下载 book.json 与全部页图并覆盖旧文件', () async {
    expect(await service.ensureCurrent(_entry(server.baseUrl, updatedAt: 'v1')),
        isTrue);

    final meta1 = _readMeta(root);
    final page1 = _firstPage(meta1);
    final imagePath1 = page1['imagePath'] as String;
    expect(meta1['updatedAt'], 'v1');
    expect((page1['segments'] as List).first['text'], '第v1版正文');
    expect(_usesVersionDir(imagePath1, 'v1'), isTrue);
    expect(File(imagePath1).readAsBytesSync(), _BookServer._pageBytes('v1'));

    // 索引版本已经更新，本地 v1 缓存判定为过期
    expect(await service.isDownloaded('book-1', version: 'v2'), isFalse);

    server.version = 'v2';
    expect(await service.ensureCurrent(_entry(server.baseUrl, updatedAt: 'v2')),
        isTrue);

    final meta2 = _readMeta(root);
    final page2 = _firstPage(meta2);
    final imagePath2 = page2['imagePath'] as String;
    expect(meta2['updatedAt'], 'v2');
    expect((page2['segments'] as List).first['text'], '第v2版正文');
    expect(_usesVersionDir(imagePath2, 'v2'), isTrue);
    expect(File(imagePath2).readAsBytesSync(), _BookServer._pageBytes('v2'));
    // 旧版本图片目录已被清掉，同名图片不会命中旧缓存
    expect(File(imagePath1).existsSync(), isFalse);
    expect(await service.isDownloaded('book-1', version: 'v2'), isTrue);
  });

  test('索引版本相同则不重复下载', () async {
    final entry = _entry(server.baseUrl, updatedAt: 'v1');
    expect(await service.ensureCurrent(entry), isTrue);

    final requestsAfterFirst = server.requests;
    expect(await service.ensureCurrent(entry), isFalse);
    expect(server.requests, requestsAfterFirst);
  });

  test('索引条目没有版本字段时沿用旧行为，不反复下载', () async {
    expect(
      await service.ensureCurrent(_entry(server.baseUrl, updatedAt: 'v1')),
      isTrue,
    );

    final noVersion = _entry(server.baseUrl);
    expect(await service.isDownloaded('book-1'), isTrue);
    final requestsAfterFirst = server.requests;
    expect(await service.ensureCurrent(noVersion), isFalse);
    expect(server.requests, requestsAfterFirst);
  });
}
