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
  final ordered = automaticHelperOrder(helpers);
  final ready = [for (final h in ordered) if (h['signed_in'] == true) h['id'] as String];
  final chosen = resolveHelper(helper, ready);
  return {
    'helpers': ordered,
    'helper': helper,
    'auto': ready.firstOrNull,
    'chosen': chosen,
    'missing': helper != 'auto' && !ready.contains(helper) ? helper : null,
    'file': '/home/u/.config/maprisma-ai/settings.json',
    'enabled': true,
    'busy': false,
    'web_search': false,
    'web_search_supported': chosen == 'claude',
  };
}

// as the core lists them since 0.16.2: model servers carry `server` and `address`, nothing is local
List<Map<String, dynamic>> _mixedHelpers() => [
  {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'verified': true},
  {'id': 'ollama:qwen3:8b', 'name': 'Ollama · qwen3:8b', 'installed': true, 'signed_in': true, 'server': 'Ollama', 'address': '127.0.0.1:11434', 'verified': true},
  {'id': 'llama:gemma-4', 'name': 'llama.cpp · gemma-4', 'installed': true, 'signed_in': true, 'server': 'llama.cpp', 'address': '127.0.0.1:8080', 'verified': true},
  {'id': 'lmstudio:phi-4', 'name': 'LM Studio · phi-4', 'installed': true, 'signed_in': true, 'server': 'LM Studio', 'address': '127.0.0.1:1234', 'verified': true},
  {'id': 'pi:local/mistral', 'name': 'pi · mistral', 'installed': true, 'signed_in': true, 'verified': true},
];

void main() {
  setUp(() => configureLanguage('en'));

  testWidgets('AiPage lists model servers in the dropdown and the Model servers section, no helper called local', (tester) async {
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

    // Model servers section: llama.cpp, LM Studio and Ollama (pi is an agent), no locality promise
    expect(find.byKey(const ValueKey('ai-model-servers')), findsOneWidget);
    expect(find.text('Model servers'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-server-ollama:qwen3:8b')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-server-llama:gemma-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-server-lmstudio:phi-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-server-pi:local/mistral')), findsNothing);
    expect(find.byTooltip('llama.cpp · gemma-4 at 127.0.0.1:8080'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-helper-forwarding')), findsOneWidget);
    expect(find.textContaining('on this PC'), findsNothing);
    expect(find.textContaining('nothing leaves'), findsNothing);
    // Automatic names the first one in Automatic's order
    expect(find.text('Automatic (llama.cpp · gemma-4)'), findsOneWidget);

    // Dropdown: plain names, no "on this PC" for anyone
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('ai-page-helper')), matching: find.byType(DropdownButton<String>)));
    await tester.pumpAndSettle();
    expect(find.textContaining('on this PC'), findsNothing);
    expect(find.text('Ollama · qwen3:8b'), findsWidgets);
    expect(find.text('llama.cpp · gemma-4'), findsWidgets);
    expect(find.text('LM Studio · phi-4'), findsWidgets);
    expect(find.text('pi · mistral'), findsWidgets);
    expect(AiPageState.choices(_helpersPayload(helpers: _mixedHelpers())).map((c) => c.$1).toList(),
        ['auto', 'llama:gemma-4', 'lmstudio:phi-4', 'ollama:qwen3:8b', 'claude', 'pi:local/mistral']);

    // Selecting LM Studio from the dropdown saves lmstudio:phi-4
    await tester.tap(find.text('LM Studio · phi-4').last);
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'ai.set_helper').last.$2, {'helper': 'lmstudio:phi-4'});

    // Clicking the llama.cpp chip in the Model servers section saves llama:gemma-4
    await tester.tap(find.byKey(const ValueKey('ai-server-llama:gemma-4')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'ai.set_helper').last.$2, {'helper': 'llama:gemma-4'});
    expect(AiPageState.serverReady(_helpersPayload(helpers: _mixedHelpers())), hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AiPage shows a brief note when no model server is running', (tester) async {
    tester.view.physicalSize = const Size(1100, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final cliOnly = [
      {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'verified': true},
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

    expect(find.byKey(const ValueKey('ai-servers-none')), findsOneWidget);
    expect(find.text('No model server running'), findsOneWidget);
    expect(find.textContaining('Ollama (127.0.0.1:11434) are found automatically'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AiPage: llama.cpp running without loadable models is not ready, not a helper', (tester) async {
    tester.view.physicalSize = const Size(1100, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final cliOnly = [
      {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'verified': true},
    ];
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async => switch (method) {
      'settings.get' => {'language': 'en'},
      'apps.list' => {'apps': <Object>[], 'desktop': 'cosmic'},
      'ai.helpers' => {
        ..._helpersPayload(helpers: cliOnly),
        'servers_without_models': [
          {
            'server': 'llama.cpp',
            'address': '127.0.0.1:8080',
            'folder': '~/models/llama',
            'text': 'llama.cpp is running — no models in ~/models/llama yet.',
          },
        ],
      },
      'jobs.list' => {'jobs': <Object>[]},
      _ => {},
    };

    await tester.pumpWidget(ManagerApp(core: core, look: const {'colors': _dark}, checkOnStart: false, relook: null, page: 'ai'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('ai-server-no-models-llama.cpp')), findsOneWidget);
    expect(find.text('llama.cpp is running — no models in ~/models/llama yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-servers-none')), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    // only the not-ready row: no empty chip row (and no divider) below it
    final section = find.byKey(const ValueKey('ai-model-servers'));
    expect(find.descendant(of: section, matching: find.byType(Wrap)), findsNothing);
    expect(find.descendant(of: section, matching: find.byType(Divider)), findsNothing);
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
                {'id': 'claude', 'name': 'Claude Code', 'installed': true, 'signed_in': true, 'verified': true},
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
    expect(find.textContaining('on this PC'), findsNothing);
    expect(find.text('Ollama · qwen3:8b'), findsOneWidget);
    expect(find.text('LM Studio · phi-4'), findsOneWidget);

    await tester.tap(find.ancestor(
      of: find.text('llama.cpp · gemma-4').last,
      matching: find.byType(CheckedPopupMenuItem<String>),
    ));
    await tester.pumpAndSettle();
    expect(setCalls, ['llama:gemma-4']);
    // before Start: where the question goes (with the address) and the forwarding warning
    expect(find.text('Your question goes to llama.cpp · gemma-4 at 127.0.0.1:8080.'), findsOneWidget);
    expect(
      find.text('llama.cpp may pass your question on to other services (for example a cloud model); Maprisma cannot check this.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AiDialog: a chosen helper that is not ready is shown as not available and Start is off', (tester) async {
    final calls = <String>[];
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      calls.add(method);
      if (method == 'ai.helpers') return _helpersPayload(helpers: _mixedHelpers(), helper: 'llama:gone');
      if (method == 'ai.set_helper') return _helpersPayload(helpers: _mixedHelpers(), helper: params['helper'] as String);
      if (method == 'ai.get') return {'run': null};
      return {};
    }

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(body: AiDialog(core: core)),
    ));
    await tester.pumpAndSettle();

    expect(find.text('llama:gone (not available)'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-helper-missing')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-destination')), findsNothing);
    final startButton = find.byKey(const ValueKey('ai-start'));
    expect(tester.widget<ButtonStyleButton>(startButton).onPressed, isNull);
    expect(calls, isNot(contains('ai.start')));

    // choosing a ready helper clears it and enables Start
    await tester.tap(find.byKey(const ValueKey('ai-helper')));
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(
      of: find.text('LM Studio · phi-4'),
      matching: find.byType(CheckedPopupMenuItem<String>),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-helper-missing')), findsNothing);
    expect(find.text('Your question goes to LM Studio · phi-4 at 127.0.0.1:1234.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-destination-warning')), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(startButton).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
