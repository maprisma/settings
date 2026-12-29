import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Shared with the Windows Presets engine. Keep fields belonging to the engine
/// when editing the layout of a card.
class WindowsPresetStore {
  WindowsPresetStore(this.file);
  final File file;
  static const limit = 512 * 1024;
  static const layouts = <int, List<String>>{
    1: ['one-window', 'floating', 'native'],
    2: ['side-by-side', 'stacked', 'floating', 'native'],
    3: ['master-left', 'master-right', 'columns', 'floating', 'native'],
    4: ['grid', 'master-left', 'master-right', 'columns', 'floating', 'native'],
  };

  static WindowsPresetStore local() {
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null || local.isEmpty)
      throw const FileSystemException('LOCALAPPDATA');
    return WindowsPresetStore(
      File(p.join(local, 'Maprisma', 'Presets', 'config.json')),
    );
  }

  Map<String, dynamic>? read() {
    if (!file.existsSync()) return null;
    final reader = file.openSync();
    late final List<int> bytes;
    try {
      if (reader.lengthSync() > limit) throw const FormatException();
      bytes = reader.readSync(limit + 1);
    } finally {
      reader.closeSync();
    }
    if (bytes.length > limit) throw const FormatException();
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map<String, dynamic> || data['presets'] is! List)
      throw const FormatException();
    final ids = <int>{};
    for (final card in data['presets'] as List) {
      if (card is! Map ||
          card['id'] is! int ||
          card['id'] < 1 ||
          card['id'] > 8 ||
          !ids.add(card['id'] as int)) {
        throw const FormatException();
      }
    }
    return data;
  }

  void save({
    required int id,
    required String name,
    required int cap,
    required String layout,
    required Map? previous,
  }) {
    if (id < 1 ||
        id > 8 ||
        name.trim().isEmpty ||
        !(layouts[cap]?.contains(layout) ?? false)) {
      throw const FormatException();
    }
    file.parent.createSync(recursive: true);
    final lock = File('${file.path}.settings-lock')
        .openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.exclusive);
      final data = read() ?? {'presets': <dynamic>[]};
      final cards = data['presets'] as List;
      final index = cards.indexWhere((card) => card['id'] == id);
      final old = index == -1 ? null : cards[index] as Map;
      if (jsonEncode(previous) != jsonEncode(old))
        throw StateError('Preset changed');
      final next = {
        ...?old,
        'id': id,
        'name': name.trim(),
        'cap': cap,
        'layout': layout,
      };
      if (index >= 0) {
        cards[index] = next;
      } else {
        cards.add(next);
      }
      final bytes = utf8.encode(jsonEncode(data));
      if (bytes.length > limit) throw const FormatException();
      final temp = File('${file.path}.${Random.secure().nextInt(1 << 32)}.tmp');
      temp.createSync(exclusive: true);
      try {
        temp.writeAsBytesSync(bytes, flush: true);
        temp.renameSync(file.path);
      } finally {
        if (temp.existsSync()) temp.deleteSync();
      }
    } finally {
      lock.closeSync();
    }
  }
}
