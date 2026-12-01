import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/ai_dialog.dart';
import 'package:maprisma_manager/ai_page.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};

Map<String, dynamic> _helpersPayload({
  required List<Map<String, dynamic>> helpers,
  String helper = 'auto',
}) {
  final ready = [for (final h in helpers) if (h['signed_in'] == true) h['id'] as String];
  final chosen = ready.contains(helper) ? helper : ready.firstOrNull;
  return {
    'helpers': helpers,
    'helper': helper,
    'auto': ready.firstOrNull,
    'chosen': chosen,
    'fallback': helper != 'auto' && !ready.contains(helper),
    'file': '/home/u/.config/maprisma-ai/settings.json',
    'enabled': true,
    'busy': false,
    'web_search': false,
    'web_search_supported': chosen == 'claude',
  };
}

List<Map<String, dynamic>> _mixedHelpers() => [
  {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false, 'verified': true},
  {'id': 'ollama:qwen3:8b', 'name': 'Ollama · qwen3:8b', 'installed': true, 'signed_in': true, 'local': true, 'verified': true},
  {'id': 'llama:gemma-4', 'name': 'llama.cpp · gemma-4', 'installed': true, 'signed_in': true, 'local': true, 'verified': true},
  {'id': 'lmstudio:phi-4', 'name': 'LM Studio · phi-4', 'installed': true, 'signed_in': true, 'local': true, 'verified': true},
  {'id': 'pi:local/mistral', 'name': 'pi · mistral', 'installed': true, 'signed_in': true, 'local': true, 'verified': true},
];

void main() {
  setUp(() => configureLanguage('en'));

  testWidgets('AiPage lists local LLMs in dropdown and Local LLMs section and allows selection', (tester) async {
    tester.view.physicalSize = const Size(1100, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var selected = 'auto';
    final calls = <(String, Map<String, dynamic>)>[];
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      calls.add((method, params));
      return switch (method) {
        'settings.get' => {'language': 'en'},
        'apps.list' => {'apps': <Object>[], 'desktop': 'cosmic'},
        'ai.helpers' => _helpersPayload(helpers: _mixedHelpers(), helper: selected),
        'ai.set_helper' => () {
          selected = params['helper'] as String;
          return _helpersPayload(helpers: _mixedHelpers(), helper: selected);
        }(),
        'jobs.list' => {'jobs': <Object>[]},
        _ => {},
      };
    }

    await tester.pumpWidget(ManagerApp(core: core, look: const {'colors': _dark}, checkOnStart: false, relook: null, page: 'ai'));
    await tester.pumpAndSettle();

    // Local LLMs section lists all 4 local models
    expect(find.byKey(const ValueKey('ai-local-llms')), findsOneWidget);
    expect(find.text('Local LLMs'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-local-ollama:qwen3:8b')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-local-llama:gemma-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-local-lmstudio:phi-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-local-pi:local/mistral')), findsOneWidget);

    // Dropdown lists Automatic, Claude Code, and every local LLM tagged "· on this PC"
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('ai-page-helper')), matching: find.byType(DropdownButton<String>)));
    await tester.pumpAndSettle();
    expect(find.text('Ollama · qwen3:8b · on this PC'), findsWidgets);
    expect(find.text('llama.cpp · gemma-4 · on this PC'), findsWidgets);
    expect(find.text('LM Studio · phi-4 · on this PC'), findsWidgets);
    expect(find.text('pi · mistral · on this PC'), findsWidgets);

    // Selecting LM Studio from the dropdown saves lmstudio:phi-4
    await tester.tap(find.text('LM Studio · phi-4 · on this PC').last);
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'ai.set_helper').last.$2, {'helper': 'lmstudio:phi-4'});

    // Clicking the Ollama chip in the Local LLMs section saves ollama:qwen3:8b
    await tester.tap(find.byKey(const ValueKey('ai-local-ollama:qwen3:8b')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'ai.set_helper').last.$2, {'helper': 'ollama:qwen3:8b'});
    expect(AiPageState.localReady(_helpersPayload(helpers: _mixedHelpers())), hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AiPage shows a brief note when no local LLM server is running', (tester) async {
    tester.view.physicalSize = const Size(1100, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final cliOnly = [
      {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false, 'verified': true},
    ];
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async => switch (method) {
      'settings.get' => {'language': 'en'},
      'apps.list' => {'apps': <Object>[], 'desktop': 'cosmic'},
      'ai.helpers' => _helpersPayload(helpers: cliOnly),
      'jobs.list' => {'jobs': <Object>[]},
      _ => {},
    };

    await tester.pumpWidget(ManagerApp(core: core, look: const {'colors': _dark}, checkOnStart: false, relook: null, page: 'ai'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('ai-local-none')), findsOneWidget);
    expect(find.text('No local LLM server running'), findsOneWidget);
    expect(find.textContaining('Ollama (:11434)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AiDialog lists local LLMs and Refresh re-probes without closing the dialog', (tester) async {
    var probeCount = 0;
    var selected = 'auto';
    final setCalls = <String>[];

    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      if (method == 'ai.helpers') {
        probeCount++;
        final list = probeCount == 1
            ? [
                {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'local': false, 'verified': true},
              ]
            : _mixedHelpers();
        return _helpersPayload(helpers: list, helper: selected);
      }
      if (method == 'ai.set_helper') {
        selected = params['helper'] as String;
        setCalls.add(selected);
        return _helpersPayload(helpers: _mixedHelpers(), helper: selected);
      }
      if (method == 'ai.get') return {'run': null};
      return {};
    }

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(body: AiDialog(core: core)),
    ));
    await tester.pumpAndSettle();

    expect(probeCount, 1);
    expect(find.byKey(const ValueKey('ai-helper-refresh')), findsOneWidget);
    expect(find.text('Claude Code'), findsOneWidget);

    // Tap Refresh beside Helper: picker to re-probe newly started local LLMs
    await tester.tap(find.byKey(const ValueKey('ai-helper-refresh')));
    await tester.pumpAndSettle();
    expect(probeCount, 2);

    // Open Helper: picker and select llama.cpp local model
    await tester.tap(find.byKey(const ValueKey('ai-helper')));
    await tester.pumpAndSettle();
    expect(find.text('Ollama · qwen3:8b · on this PC'), findsOneWidget);
    expect(find.text('llama.cpp · gemma-4 · on this PC'), findsOneWidget);
    expect(find.text('LM Studio · phi-4 · on this PC'), findsOneWidget);

    await tester.tap(find.ancestor(
      of: find.text('llama.cpp · gemma-4 · on this PC'),
      matching: find.byType(CheckedPopupMenuItem<String>),
    ));
    await tester.pumpAndSettle();
    expect(setCalls, ['llama:gemma-4']);
    expect(find.text('llama.cpp · gemma-4 · on this PC'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
