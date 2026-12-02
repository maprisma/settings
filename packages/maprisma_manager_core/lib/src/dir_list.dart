import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ai/posix.dart' show Posix;
import 'context.dart';
import 'translations.dart';

/// `listSync` that never throws: an unreadable folder or a symlink loop reads as empty, so one bad
/// folder in XDG_DATA_DIRS or ~/.config/omarchy/plugins cannot break a whole page.
List<FileSystemEntity> listDirSafe(Directory dir, {bool followLinks = true}) {
  try {
    return dir.listSync(followLinks: followLinks);
  } on FileSystemException {
    return const [];
  }
}

/// The `*.desktop` files under [root] (sub-folders too, as XDG application folders allow), at most
/// [maxFiles] and [maxDepth] folders deep. Folder symlinks are not followed (no loops); a symlink to
/// a file counts like the file.
List<File> desktopFilesUnder(Directory root, {int maxFiles = 4000, int maxDepth = 4, int maxEntries = 20000}) {
  final out = <File>[];
  var entries = 0;
  void walk(Directory d, int depth) {
    for (final ent in listDirSafe(d, followLinks: false)) {
      if (out.length >= maxFiles || ++entries > maxEntries) return;
      if (ent is Directory) {
        if (depth < maxDepth) walk(ent, depth + 1);
      } else if (ent.path.endsWith('.desktop')) {
        if (ent is File) {
          out.add(ent);
        } else if (ent is Link && FileSystemEntity.typeSync(ent.path) == FileSystemEntityType.file) {
          out.add(File(ent.path));
        }
      }
    }
  }

  walk(root, 0);
  return out;
}

/// The most a .desktop file may hold to be read (real ones are a few KiB; a huge or endless file in
/// an applications folder must not stall or fill memory).
const maxDesktopFileBytes = 256 * 1024;

/// [f]'s text when it is a regular file (or, unless [followLinks] is false, a link to one) of at
/// most [maxBytes] bytes and valid UTF-8 (or any bytes with [allowMalformed]), else null. The file
/// is opened first (non-blocking, so a FIFO or device never blocks) and its type and size are checked
/// on the opened descriptor, so a file swapped in after a check is caught; the read never goes past
/// [maxBytes] even when the file grows.
String? readTextCapped(File f, {int maxBytes = maxDesktopFileBytes, bool allowMalformed = false, bool followLinks = true}) {
  final bytes = readBytesCapped(f, maxBytes: maxBytes, followLinks: followLinks);
  if (bytes == null) return null;
  try {
    return utf8.decode(bytes, allowMalformed: allowMalformed);
  } on FormatException {
    return null;
  }
}

/// [f]'s bytes on the terms of [readTextCapped] (without the UTF-8 check), else null.
Uint8List? readBytesCapped(File f, {int maxBytes = maxDesktopFileBytes, bool followLinks = true}) =>
    Posix.instance.readRegular(f.path, maxBytes, follow: followLinks);

/// The most entries of one folder a scan looks at.
const maxListedEntries = 20000;

/// The entries of [dir] (not following links), at most [maxEntries]: the listing is streamed and
/// stopped there, so a folder with millions of entries is never read whole. An unreadable folder
/// reads as empty.
Future<List<FileSystemEntity>> listDirCapped(Directory dir, int maxEntries) async {
  final out = <FileSystemEntity>[];
  if (maxEntries <= 0) return out;
  try {
    await for (final e in dir.list(followLinks: false)) {
      out.add(e);
      if (out.length >= maxEntries) break;
    }
  } on FileSystemException {
    // what was read so far
  }
  return out;
}

/// Refuses to write through [path] when it is a symbolic link (dangling ones too): our own files are
/// replaced in place, never followed somewhere else.
void refuseSymlink(String path) {
  if (FileSystemEntity.isLinkSync(path)) throw RouteError('refused', trf('Refusing symlink: {0}', [path]));
}
