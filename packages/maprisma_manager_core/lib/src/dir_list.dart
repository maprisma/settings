import 'dart:io';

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
