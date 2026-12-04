// The AI helper's label in the helper row and Settings › Helper: a catalog entry nobody has
// tried with its agent yet is "(untested)", in every language.
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/ai_dialog.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';

void main() {
  tearDown(() => configureLanguage('en'));

  test('an unverified helper is labelled (untested); a tested one is not', () {
    expect(AiDialogState.helperName({'name': 'Gemini CLI', 'verified': false}), 'Gemini CLI (untested)');
    expect(AiDialogState.helperName({'name': 'Claude Code', 'verified': true}), 'Claude Code');
    expect(AiDialogState.helperName({'name': 'Claude Code'}), 'Claude Code');
    // 0.16.2: no helper is labelled local (a stale `local` flag changes nothing)
    expect(AiDialogState.helperName({'name': 'llama.cpp · qwen', 'local': true, 'address': '127.0.0.1:8080', 'verified': true}), 'llama.cpp · qwen');
    for (final code in ['de', 'fr', 'es', 'it', 'pt', 'nl', 'pl']) {
      configureLanguage(code);
      final label = AiDialogState.helperName({'name': 'Gemini CLI', 'verified': false});
      expect(label, startsWith('Gemini CLI ('), reason: code);
      expect(label, isNot('Gemini CLI (untested)'), reason: code);
    }
  });
}
