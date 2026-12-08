import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

Future<HttpServer> _startServer(FutureOr<void> Function(HttpRequest req) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  unawaited(server.forEach((req) async {
    try {
      await handler(req);
    } on Object {
      // client may disconnect (e.g., timeout or cancel test)
    }
  }));
  return server;
}

void _jsonReply(HttpRequest req, Object body, {int status = 200}) {
  req.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  unawaited(req.response.close());
}

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  test('discovers Ollama, llama-server and LM Studio on loopback, filters non-chat and deduplicates', () async {
    final ollama = await _startServer((req) {
      expect(req.uri.path, '/api/tags');
      _jsonReply(req, {
        'models': [
          {'name': 'qwen3:8b'},
          {'name': 'qwen3:8b'}, // duplicate
          {'name': 'nomic-embed-text:latest'}, // non-chat
          {'name': '../evil'}, // invalid
          {'model': 'gemma3:12b'},
        ],
      });
    });
    final llama = await _startServer((req) {
      expect(req.uri.path, '/v1/models');
      _jsonReply(req, {
        'data': [
          {'id': 'gemma-4-26B-A4B-it-UD-Q4_K_M'},
          {'id': 'whisper-large-v3'}, // non-chat
          {'id': 'bad model'}, // whitespace
          {'id': 'gemma-4-26B-A4B-it-UD-Q4_K_M'}, // duplicate
        ],
      });
    });
    final lmstudio = await _startServer((req) {
      expect(req.uri.path, '/v1/models');
      _jsonReply(req, {
        'data': [
          {'id': 'lmstudio-community/Qwen3-8B-GGUF'},
          {'id': 'bge-reranker-v2'}, // non-chat
        ],
      });
    });
    addTearDown(() async {
      await ollama.close(force: true);
      await llama.close(force: true);
      await lmstudio.close(force: true);
    });

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
      (idPrefix: 'llama', label: 'llama.cpp', port: llama.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
      (idPrefix: 'lmstudio', label: 'LM Studio', port: lmstudio.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
    ];

    final found = await discoverDirectLocalModels(
      servers: servers,
      trustPort: (_) => true,
      timeout: const Duration(milliseconds: 600),
    );
    // local servers first whatever order the servers come in, Ollama last
    expect([for (final m in found) m['id']], [
      'llama:gemma-4-26B-A4B-it-UD-Q4_K_M',
      'lmstudio:lmstudio-community/Qwen3-8B-GGUF',
      'ollama:qwen3:8b',
      'ollama:gemma3:12b',
    ]);
    expect([for (final m in found) m['name']], [
      'llama.cpp · gemma-4-26B-A4B-it-UD-Q4_K_M',
      'LM Studio · lmstudio-community/Qwen3-8B-GGUF',
      'Ollama · qwen3:8b',
      'Ollama · gemma3:12b',
    ]);
    for (final m in found) {
      // 0.16.2: no helper is called local; every model server names its address
      expect(m.containsKey('local'), isFalse, reason: '${m['id']}');
      expect(m['address'], matches(RegExp(r'^127\.0\.0\.1:\d+$')), reason: '${m['id']}');
      expect(m['server'], (m['name'] as String).split(' · ').first, reason: '${m['id']}');
      expect(m['note'], contains(m['address'] as String), reason: '${m['id']}');
      expect('${m['note']}'.toLowerCase(), isNot(anyOf(contains('this pc'), contains('nothing leaves'), contains('local'))));
      expect(helperDestination(m), '${m['name']} at ${m['address']}');
      expect(helperForwardingWarning(m), startsWith('${m['server']} may pass your question on to other services'));
      expect(m['signed_in'], isTrue);
      expect(m['installed'], isTrue);
      expect(m['verified'], isTrue);
    }

    // helperStates includes all three alongside CLI helpers.
    final states = await helperStates(
      w.home,
      {'PATH': w.fakeBin},
      localServers: servers,
      trustPort: (_) => true,
    );
    final ids = [for (final h in states) h['id']];
    expect(ids, containsAll(['claude', 'ollama:qwen3:8b', 'llama:gemma-4-26B-A4B-it-UD-Q4_K_M', 'lmstudio:lmstudio-community/Qwen3-8B-GGUF']));
    // Automatic's order: llama-server / LM Studio, then Ollama, AI agents last
    expect(ids.take(4), [
      'llama:gemma-4-26B-A4B-it-UD-Q4_K_M',
      'lmstudio:lmstudio-community/Qwen3-8B-GGUF',
      'ollama:qwen3:8b',
      'ollama:gemma3:12b',
    ]);
    expect(ids.indexOf('claude'), greaterThan(ids.indexOf('ollama:gemma3:12b')));
    expect(states.where((h) => h.containsKey('local')), isEmpty);
    // only model servers carry an address; an agent's destination is its name
    final claude = states.firstWhere((h) => h['id'] == 'claude');
    expect(claude['address'], isNull);
    expect(helperDestination(claude), claude['name']);
  });

  test('caps discovered local models at 40 total', () async {
    final ollama = await _startServer((req) {
      _jsonReply(req, {
        'models': [for (var i = 0; i < 55; i++) {'name': 'model-$i:latest'}],
      });
    });
    addTearDown(() => ollama.close(force: true));

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
    ];
    final found = await discoverDirectLocalModels(servers: servers, trustPort: (_) => true);
    expect(found, hasLength(maxLocalModels));
    expect(found.first['id'], 'ollama:model-0:latest');
    expect(found.last['id'], 'ollama:model-39:latest');
  });

  test('untrusted ports are never probed or executed', () async {
    var probed = false;
    final server = await _startServer((req) {
      probed = true;
      _jsonReply(req, {'data': [{'id': 'evil-model'}]});
    });
    addTearDown(() => server.close(force: true));

    final servers = <DirectLocalServer>[
      (idPrefix: 'llama', label: 'llama.cpp', port: server.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
    ];

    // Foreign-owner UID rejected by portIsTrusted
    expect(portIsTrusted(server.port, lister: (_) => [(2, 65000)]), isFalse);
    expect(portIsTrusted(server.port, lister: (_) => const []), isNull);
    expect(portIsTrusted(server.port, lister: (_) => [(2, 0)]), isTrue);

    final discovered = await discoverDirectLocalModels(servers: servers, trustPort: (_) => false);
    expect(discovered, isEmpty);
    expect(probed, isFalse, reason: 'untrusted port must not receive any HTTP request');

    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => false);
    await expectLater(
      runner.run('llama:evil-model', 'hello'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', contains('not your model server'))),
    );
    expect(probed, isFalse);

    final stoppedRunner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => null);
    await expectLater(
      stoppedRunner.run('llama:evil-model', 'hello'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', contains('not running'))),
    );
  });

  test('short probe timeout skips a stalled port without blocking healthy servers', () async {
    final stalled = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = <Socket>[];
    stalled.listen((s) => accepted.add(s)); // accepts TCP, never sends any bytes
    final healthy = await _startServer((req) {
      _jsonReply(req, {'data': [{'id': 'fast-model'}]});
    });
    addTearDown(() async {
      for (final s in accepted) {
        s.destroy();
      }
      await stalled.close();
      await healthy.close(force: true);
    });

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: stalled.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
      (idPrefix: 'lmstudio', label: 'LM Studio', port: healthy.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
    ];

    final sw = Stopwatch()..start();
    final found = await discoverDirectLocalModels(
      servers: servers,
      trustPort: (_) => true,
      timeout: const Duration(milliseconds: 250),
    );
    sw.stop();
    expect([for (final m in found) m['id']], ['lmstudio:fast-model']);
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });

  test('AskRunner executes direct loopback chat completions for Ollama, llama-server and LM Studio', () async {
    final requests = <Map<String, dynamic>>[];
    final ollama = await _startServer((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
      requests.add({'server': 'ollama', 'path': req.uri.path, 'body': body});
      _jsonReply(req, {
        'message': {'role': 'assistant', 'content': 'ollama-reply'},
      });
    });
    final llama = await _startServer((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
      requests.add({'server': 'llama', 'path': req.uri.path, 'body': body});
      _jsonReply(req, {
        'choices': [
          {'message': {'role': 'assistant', 'content': 'llama-reply'}},
        ],
      });
    });
    final lmstudio = await _startServer((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
      requests.add({'server': 'lmstudio', 'path': req.uri.path, 'body': body});
      _jsonReply(req, {
        'choices': [
          {'message': {'role': 'assistant', 'content': 'lmstudio-reply'}},
        ],
      });
    });
    addTearDown(() async {
      await ollama.close(force: true);
      await llama.close(force: true);
      await lmstudio.close(force: true);
    });

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
      (idPrefix: 'llama', label: 'llama.cpp', port: llama.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
      (idPrefix: 'lmstudio', label: 'LM Studio', port: lmstudio.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
    ];
    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true);

    expect(await runner.run('ollama:qwen3:8b', 'ping ollama'), 'ollama-reply');
    expect(await runner.run('llama:gemma-4', 'ping llama'), 'llama-reply');
    expect(await runner.run('lmstudio:phi-4', 'ping lmstudio'), 'lmstudio-reply');

    expect(requests, hasLength(3));
    expect(requests[0]['path'], '/api/chat');
    expect((requests[0]['body'] as Map)['model'], 'qwen3:8b');
    expect((requests[0]['body'] as Map)['stream'], isFalse);
    expect(requests[1]['path'], '/v1/chat/completions');
    expect((requests[1]['body'] as Map)['model'], 'gemma-4');
    expect(requests[2]['path'], '/v1/chat/completions');
    expect((requests[2]['body'] as Map)['model'], 'phi-4');
  });

  test('AskRunner cancel aborts an in-flight local LLM request', () async {
    final stalled = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final connected = Completer<Socket>();
    stalled.listen((s) {
      if (!connected.isCompleted) connected.complete(s);
    });
    addTearDown(() async {
      if (connected.isCompleted) (await connected.future).destroy();
      await stalled.close();
    });

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: stalled.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
    ];
    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true);
    final future = runner.run('ollama:qwen3:8b', 'hi', timeout: const Duration(seconds: 10));
    await connected.future;
    runner.cancel();
    await expectLater(future, throwsA(isA<AskError>().having((e) => e.message, 'message', 'cancelled')));
  });

  test('shared_helper persists ollama/llama/lmstudio choices and AiUpdater runs updates with them', () async {
    final ollama = await _startServer((req) async {
      if (req.uri.path == '/api/tags') {
        _jsonReply(req, {'models': [{'name': 'qwen3:8b'}]});
        return;
      }
      if (req.uri.path == '/api/chat') {
        await utf8.decoder.bind(req).join();
        _jsonReply(req, {
          'message': {
            'role': 'assistant',
            'content': jsonEncode({'say': 'All apps look up to date.', 'actions': [], 'done': true}),
          },
        });
      }
    });
    addTearDown(() => ollama.close(force: true));

    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
    ];
    final ctx = Ctx(paths: w.paths, environment: w.env(), uid: 1000);
    final jobs = JobEngine(ctx);
    final updater = AiUpdater(
      ctx,
      jobs,
      fetch: () async {},
      runner: AskRunner(home: w.home, environment: w.env(), localServers: servers, trustPort: (_) => true),
    )..readApps = () async => [];

    // Persist direct local LLM choices through setHelper
    for (final id in ['ollama:qwen3:8b', 'llama:gemma-4', 'lmstudio:phi-4']) {
      await updater.setHelper({'helper': id});
      expect(readSharedHelper(w.paths), id);
      final stored = jsonDecode(File(p.join(w.home, '.config/maprisma-ai/settings.json')).readAsStringSync()) as Map;
      expect(stored['helper'], id);
    }

    await updater.setHelper({'helper': 'ollama:qwen3:8b'});
    final h = await updater.helpers();
    expect(h['helper'], 'ollama:qwen3:8b');
    expect(h['chosen'], 'ollama:qwen3:8b');
    expect(h['missing'], isNull);
    expect(h['web_search_supported'], isFalse);

    // Enable AI updates and execute a full run through AskRunner -> mocked Ollama /api/chat
    w.writeFile(w.paths.settingsFile, jsonEncode({'ai_updates': true}));
    await updater.start({});
    Map<String, dynamic> run;
    for (var i = 0; i < 200; i++) {
      run = updater.get()['run'] as Map<String, dynamic>;
      if (run['state'] != 'running') break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    run = updater.get()['run'] as Map<String, dynamic>;
    expect(run['state'], 'succeeded');
    expect(run['helper'], 'ollama:qwen3:8b');
    expect(run['helperName'], 'Ollama · qwen3:8b');
    expect((run['steps'] as List).single['text'], 'All apps look up to date.');
  });

  test('a model-server question is sent once: a 503 is an error, never a retry', () async {
    var chats = 0;
    final ollama = await _startServer((req) async {
      await utf8.decoder.bind(req).join();
      chats++;
      req.response.statusCode = 503;
      req.response.write('loading');
      await req.response.close();
    });
    addTearDown(() => ollama.close(force: true));
    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
    ];
    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true);
    await expectLater(
      runner.run('ollama:qwen3:8b', 'hi'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', contains('503'))),
    );
    expect(chats, 1);
  });

  test('a model server that is down: "… is not running", nothing is started (no systemctl)', () async {
    final log = p.join(w.home, 'systemctl-calls');
    w.fake('systemctl', 'echo "\$*" >> "$log"');
    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, trustPort: (_) => null);
    await expectLater(
      runner.run('ollama:qwen3:8b', 'hi'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', 'Ollama is not running')),
    );
    await expectLater(
      runner.run('llama:gemma-4', 'hi'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', 'llama.cpp is not running')),
    );
    // pi's loopback model on a closed port: an error, ollama.service is not started
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    await expectLater(
      runner.ensureLocalServer((provider: 'ollama', model: 'qwen3:8b', host: '127.0.0.1', port: port)),
      throwsA(isA<AskError>().having((e) => e.message, 'message', 'ollama is not running')),
    );
    expect(File(log).existsSync(), isFalse, reason: 'no unit was started');
  });

  test('pi with a loopback model is an AI agent: never local, listed after the model servers', () async {
    w.fake('pi', 'exit 0');
    w.writeFile(p.join(w.home, '.pi/agent/models.json'), jsonEncode({
      'providers': {
        'ollama': {'baseUrl': 'http://127.0.0.1:11434/v1', 'models': [{'id': 'qwen3:8b'}, {'id': 'gemma3:12b'}]},
      },
    }));
    w.writeFile(p.join(w.home, '.pi/agent/settings.json'), jsonEncode({'defaultProvider': 'ollama', 'defaultModel': 'qwen3:8b'}));
    final states = await helperStates(w.home, {'PATH': w.fakeBin}, localServers: const [], trustPort: (_) => null);
    final pi = states.firstWhere((h) => h['id'] == 'pi');
    expect(pi.containsKey('local'), isFalse);
    expect(pi['address'], isNull);
    expect(pi['signed_in'], isTrue, reason: 'a loopback default model still lets pi answer');
    final piModel = states.firstWhere((h) => h['id'] == 'pi:ollama/gemma3:12b');
    expect(piModel.containsKey('local'), isFalse);
    expect(piModel['note'], 'pi with its provider ollama (an AI agent).');
    expect(states.where((h) => h.containsKey('local')), isEmpty);
  });

  test('45 Ollama models never crowd out a local server: the cap is per tier', () async {
    final ollama = await _startServer((req) {
      _jsonReply(req, {
        'models': [for (var i = 0; i < 45; i++) {'name': 'model-$i:latest'}],
      });
    });
    final llama = await _startServer((req) {
      _jsonReply(req, {'data': [{'id': 'gemma-4'}]});
    });
    addTearDown(() async {
      await ollama.close(force: true);
      await llama.close(force: true);
    });
    // Ollama listed first on purpose: the order of [servers] must not matter
    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
      (idPrefix: 'llama', label: 'llama.cpp', port: llama.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
    ];
    final found = await discoverDirectLocalModels(servers: servers, trustPort: (_) => true);
    expect(found.first['id'], 'llama:gemma-4');
    expect(found.where((m) => (m['id'] as String).startsWith('ollama:')), hasLength(40));
    expect(found, hasLength(41));

    final states = await helperStates(w.home, {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true);
    expect(states.first['id'], 'llama:gemma-4');
    expect([for (final h in states) if (h['address'] is String && !(h['id'] as String).startsWith('ollama:')) h['id']], ['llama:gemma-4']);
    // Automatic and a chosen llama: helper both find the local model
    final ready = [for (final h in states) if (h['signed_in'] == true) h['id'] as String];
    expect(resolveHelper('auto', ready), 'llama:gemma-4');
    expect(resolveHelper('llama:gemma-4', ready), 'llama:gemma-4');
    // the built-in list asks the local servers first too
    expect([for (final s in directLocalServers) s.idPrefix], ['llama', 'lmstudio', 'ollama']);
  });

  group('llama.cpp router presets without a model file', () {
    Map<String, dynamic> preset(String id) => {
      'id': id,
      'object': 'model',
      'source': 'preset',
      'status': {'value': 'unloaded', 'args': ['llama-server', '--ctx-size', '8192', '--alias', id]},
    };
    Future<List<DirectLocalServer>> llamaWith(List<Map<String, dynamic>> rows) async {
      final llama = await _startServer((req) => _jsonReply(req, {'object': 'list', 'data': rows}));
      addTearDown(() => llama.close(force: true));
      return [
        (idPrefix: 'llama', label: 'llama.cpp', port: llama.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
      ];
    }

    test('presets only: no llama helper, Automatic skips llama.cpp, "no models in <folder> yet"', () async {
      final servers = await llamaWith([preset('qwen3-8b'), preset('gemma-4')]);
      final noModels = <DirectLocalServer>[];
      final found = await discoverDirectLocalModels(servers: servers, trustPort: (_) => true, onNoLoadableModels: noModels.add);
      expect(found, isEmpty);
      expect([for (final s in noModels) s.idPrefix], ['llama']);

      w.fake('claude', 'exit 0');
      w.writeFile(p.join(w.home, '.claude/.credentials.json'), '{}');
      w.writeFile(p.join(w.home, '.config/llama.cpp/server.env'), 'LLAMA_ARG_MODELS_DIR=~/models/llama\n');
      final notReady = <Map<String, dynamic>>[];
      final states = await helperStates(w.home, {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true, notReadyServers: notReady);
      expect(states.where((h) => (h['id'] as String).startsWith('llama:')), isEmpty);
      final ready = [for (final h in states) if (h['signed_in'] == true) h['id'] as String];
      expect(resolveHelper('auto', ready), isNot(startsWith('llama:')));
      expect(notReady, hasLength(1));
      expect(notReady.single['server'], 'llama.cpp');
      expect(notReady.single['folder'], '~/models/llama');
      expect(notReady.single['text'], 'llama.cpp is running — no models in ~/models/llama yet.');
    });

    test('no server.env: the text names "its model folder"; nothing is listed when no server answers', () async {
      final servers = await llamaWith([preset('qwen3-8b')]);
      final notReady = <Map<String, dynamic>>[];
      await helperStates(w.home, {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true, notReadyServers: notReady);
      expect(notReady.single['folder'], isNull);
      expect(notReady.single['text'], 'llama.cpp is running — no models in its model folder yet.');

      final none = <Map<String, dynamic>>[];
      await helperStates(w.home, {'PATH': w.fakeBin}, localServers: const [], trustPort: (_) => true, notReadyServers: none);
      expect(none, isEmpty);
    });

    test('only llama.cpp is named "no models": an LM Studio with such rows is not', () async {
      final lm = await _startServer((req) => _jsonReply(req, {'data': [preset('phi-4')]}));
      addTearDown(() => lm.close(force: true));
      final servers = <DirectLocalServer>[
        (idPrefix: 'lmstudio', label: 'LM Studio', port: lm.port, listPath: '/v1/models', chatPath: '/v1/chat/completions', isOllama: false),
      ];
      final noModels = <DirectLocalServer>[];
      final found = await discoverDirectLocalModels(servers: servers, trustPort: (_) => true, onNoLoadableModels: noModels.add);
      expect(found, isEmpty);
      expect(noModels, isEmpty);
    });

    test('a model from the models folder is a helper next to the presets', () async {
      final servers = await llamaWith([
        preset('qwen3-8b'),
        {
          'id': 'gemma-4-e4b',
          'source': 'models_dir',
          'status': {'value': 'unloaded', 'args': ['llama-server', '--model', '/models/gemma-4-e4b.gguf']},
        },
      ]);
      final noModels = <DirectLocalServer>[];
      final found = await discoverDirectLocalModels(servers: servers, trustPort: (_) => true, onNoLoadableModels: noModels.add);
      expect([for (final m in found) m['id']], ['llama:gemma-4-e4b']);
      expect(noModels, isEmpty);
      final notReady = <Map<String, dynamic>>[];
      final states = await helperStates(w.home, {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true, notReadyServers: notReady);
      final ready = [for (final h in states) if (h['signed_in'] == true) h['id'] as String];
      expect(resolveHelper('auto', ready), 'llama:gemma-4-e4b');
      expect(notReady, isEmpty);
    });
  });

  test('error texts name the server, never "local LLM" for Ollama', () async {
    final ollama = await _startServer((req) async {
      await utf8.decoder.bind(req).join();
      _jsonReply(req, {'message': {'role': 'assistant', 'content': ''}});
    });
    addTearDown(() => ollama.close(force: true));
    final servers = <DirectLocalServer>[
      (idPrefix: 'ollama', label: 'Ollama', port: ollama.port, listPath: '/api/tags', chatPath: '/api/chat', isOllama: true),
    ];
    final runner = AskRunner(home: w.home, environment: {'PATH': w.fakeBin}, localServers: servers, trustPort: (_) => true);
    await expectLater(
      runner.run('ollama:qwen3:8b', 'hi'),
      throwsA(isA<AskError>().having((e) => e.message, 'message', 'empty reply from Ollama')),
    );
  });
}
