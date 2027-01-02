/// Ask AI's generic runner & helper discovery for Maprisma Settings, backed by `maprisma_core_kit`.
library;

import 'package:maprisma_core_kit/ai.dart' as kit;

import '../translations.dart';

export 'package:maprisma_core_kit/ai.dart'
    show
        AskError,
        AskRunner,
        DirectLocalServer,
        Helper,
        LocalModel,
        askTimeout,
        canSearchWeb,
        catalogEnv,
        codexOff,
        directLocalServers,
        folderSize,
        helperEnv,
        jailArgv,
        localHelperId,
        localHosts,
        localJson,
        localKey,
        localModelOf,
        localProbeTimeout,
        localState,
        maxAnswerBytes,
        maxLocalModels,
        maxLocalProbeBytes,
        ollamaPort,
        parseDirectLocalHelper,
        portIsTrusted,
        realBinary,
        removeWork,
        unchunk,
        withWebTools;

bool isLocalHelperId(String id) => kit.isLocalServerHelperId(id);
bool isOllamaHelperId(String id) => kit.isOllamaServerHelperId(id);
int helperTier(String id) => kit.sharedHelperTier(id);
List<String> orderHelperIds(Iterable<String> ids) => kit.orderSharedHelperIds(ids);
List<Map<String, dynamic>> automaticHelperOrder(Iterable<Map<String, dynamic>> states) =>
    kit.automaticSharedOrder(states);

List<kit.Helper> get helpers => kit.askHelpers(appName: 'Maprisma Settings', fmt: trf);

List<kit.Helper> helpersFrom(kit.HelpersCatalog catalog) =>
    kit.askHelpersFrom(catalog, appName: 'Maprisma Settings', fmt: trf);

kit.Helper? helperFor(String id) => kit.askHelperFor(id, helpers: helpers);

String helperDestination(Map h) => kit.helperDestination(h, fmt: trf);

String helperForwardingWarning(Map h) => kit.helperForwardingWarning(h, appName: 'Maprisma', fmt: trf);

Map<String, dynamic> noModelsServer(kit.DirectLocalServer s, String home, Map<String, String> environment) =>
    kit.noModelsServer(s, home, environment, fmt: trf);

Future<List<Map<String, dynamic>>> discoverDirectLocalModels({
  List<kit.DirectLocalServer> servers = kit.directLocalServers,
  bool? Function(int port)? trustPort,
  Duration timeout = kit.localProbeTimeout,
  int limit = kit.maxLocalModels,
  void Function(kit.DirectLocalServer server)? onNoLoadableModels,
}) => kit.discoverDirectLocalModels(
  servers: servers,
  trustPort: trustPort,
  timeout: timeout,
  limit: limit,
  appName: 'Maprisma Settings',
  fmt: trf,
  onNoLoadableModels: onNoLoadableModels,
);

Future<List<Map<String, dynamic>>> helperStates(
  String home,
  Map<String, String> environment, {
  List<kit.DirectLocalServer> localServers = kit.directLocalServers,
  bool? Function(int port)? trustPort,
  Duration probeTimeout = kit.localProbeTimeout,
  List<Map<String, dynamic>>? notReadyServers,
}) async {
  final states = await kit.discoverAskHelpers(
  home: home,
  environment: environment,
  appName: 'Maprisma Settings',
  fmt: trf,
  includeDirectLocalServers: true,
  localServers: localServers,
  trustPort: trustPort,
  probeTimeout: probeTimeout,
  notReadyServers: notReadyServers,
  );
  for (final state in states) {
    final id = state['id'] as String;
    if (id.startsWith('pi:') && state['note'] == '') {
      final model = kit.localModelOf(id, home);
      if (model != null) state['note'] = trf('pi with its provider {0} (an AI agent).', [model.provider]);
    }
  }
  return states;
}
