import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('EffectsService allowlist & Lua rendering', () {
    test('only safe allowlisted fields survive clean and renderLua', () {
      final lua = EffectsService.renderLua({
        'general:layout': 'master"); evil()',
        'general:snap:enabled': true,
        'decoration:rounding': true,
        'decoration:active_opacity': double.nan,
        'decoration:dim_strength': double.infinity,
        'unknown': 'evil',
      });
      expect(lua, contains('hl.config({ general = { snap = { enabled = true } } })'));
      for (final bad in const ['evil', 'rounding', 'opacity', 'dim_strength', 'layout =']) {
        expect(lua, isNot(contains(bad)));
      }
    });

    test('all 30 options round-trip cleanly', () {
      final values = <String, Object>{
        for (final e in EffectsService.options.entries)
          e.key: switch (e.value.kind) {
            'layout' => 'master',
            'toggle' => false,
            'pixels' => e.value.high.round(),
            _ => e.value.high,
          },
      };
      expect(EffectsService.clean(values), equals(values));
      final lines = EffectsService.renderLua(values).trim().split('\n');
      expect(lines.length, equals(EffectsService.options.length));
    });

    test('normalizes uniform CSS gaps and rejects asymmetric gaps', () {
      expect(EffectsService.normalizeLiveValue('general:gaps_in', '5 5 5 5'), equals(5));
      expect(EffectsService.normalizeLiveValue('general:gaps_out', '10,10,10,10'), equals(10));
      final asym = EffectsService.normalizeLiveValue('general:gaps_in', '5 10 5 10');
      expect(asym, equals('5 10 5 10'));
      expect(EffectsService.options['general:gaps_in']!.accepts(asym), isFalse);
    });
  });

  group('PowerService.readBatteries', () {
    test('handles partial values, device batteries, 0% and >100% health, and empty dir', () {
      final tmp = Directory.systemTemp.createTempSync('maprisma-bat-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      expect(PowerService.readBatteries(root: tmp.path), isEmpty);

      void addSupply(String name, List<String> lines) {
        final d = Directory(p.join(tmp.path, name))..createSync();
        if (lines.isNotEmpty) {
          File(p.join(d.path, 'uevent')).writeAsStringSync(
            'POWER_SUPPLY_TYPE=Battery\n${lines.map((l) => 'POWER_SUPPLY_$l\n').join()}',
          );
        }
      }

      addSupply('BAT0', ['CAPACITY=61', 'ENERGY_FULL=80', 'ENERGY_FULL_DESIGN=100', 'CYCLE_COUNT=0']);
      addSupply('BAT1', ['CAPACITY=0', 'ENERGY_FULL=0', 'ENERGY_FULL_DESIGN=100']);
      addSupply('BAT2', ['CAPACITY=100', 'CHARGE_FULL=105', 'CHARGE_FULL_DESIGN=100', 'CYCLE_COUNT=7']);
      addSupply('BAT3', []);
      addSupply('mouse', ['SCOPE=Device', 'CAPACITY=21']);
      addSupply('absent', ['PRESENT=0', 'CAPACITY=0']);

      expect(PowerService.readBatteries(root: tmp.path), equals([
        {'charge': 61, 'health': 80, 'cycles': 0},
        {'charge': 0, 'health': 0},
        {'charge': 100, 'health': 100, 'cycles': 7},
      ]));
    });
  });
}
