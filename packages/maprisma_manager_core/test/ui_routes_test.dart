// Every route the Flutter UI calls by name must exist in the core (a renamed route used to make
// "Add shortcut" on the Apps pages fail with unknown_route before the dialog opened).
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:test/test.dart';

void main() {
  test('every core(...) route named in flutter_app/lib exists', () {
    final home = Directory.systemTemp.createTempSync('ms-routes-');
    addTearDown(() => home.deleteSync(recursive: true));
    final core = CoreService(environment: {'HOME': home.path, 'PATH': '/usr/bin:/bin'});
    final known = core.routes.keys.toSet();
    final lib = Directory('../../flutter_app/lib');
    expect(lib.existsSync(), isTrue);
    final call = RegExp(r"""core\(\s*'([a-z_]+\.[A-Za-z_.]+)'""");
    final missing = <String>{};
    var seen = 0;
    for (final f in lib.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final m in call.allMatches(f.readAsStringSync())) {
        seen++;
        if (!known.contains(m.group(1))) missing.add('${m.group(1)} (${f.path.split('/').last})');
      }
    }
    expect(seen, greaterThan(20));
    expect(missing, isEmpty);
  });
}
