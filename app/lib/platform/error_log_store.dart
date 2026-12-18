/// 诊断日志持久化存储（写入 App 私有沙箱 `files/diagnostics/error_log.json`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../core/error_log.dart';

class ErrorLogStore {
  ErrorLogStore({String? directory}) : _directory = directory;

  final String? _directory;
  File? _cachedFile;
  Future<void> _writeChain = Future<void>.value();

  Future<File> _file() async {
    final cached = _cachedFile;
    if (cached != null) return cached;
    final dir = _directory != null
        ? Directory(_directory)
        : Directory(
            p.join(p.dirname(await getDatabasesPath()), 'files', 'diagnostics'),
          );
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'error_log.json'));
    _cachedFile = file;
    return file;
  }

  Future<List<ErrorLogEntry>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const <ErrorLogEntry>[];
      final raw = await file.readAsString();
      return ErrorLog.decodeJsonList(raw);
    } catch (_) {
      return const <ErrorLogEntry>[];
    }
  }

  /// 串行排队落盘，防止并发写损坏 JSON 文件。
  Future<void> save(ErrorLog log) {
    final snapshot = log.encodeJsonList();
    _writeChain = _writeChain.then((_) async {
      try {
        final file = await _file();
        await file.writeAsString(snapshot, flush: true);
      } catch (_) {
        // 落盘失败不能再抛进异常钩子引起无限递归
      }
    });
    return _writeChain;
  }

  Future<void> clear() {
    _writeChain = _writeChain.then((_) async {
      try {
        final file = await _file();
        if (await file.exists()) await file.delete();
      } catch (_) {}
    });
    return _writeChain;
  }
}
