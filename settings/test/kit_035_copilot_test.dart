// maprisma-kit v0.3.5: the shipped helpers catalog is version 7 and Copilot's ask always denies
// file reads and built-in MCP servers; Narrator runs Copilot with exactly that catalog argv.
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_narrator/ask_ai.dart';

void main() {
  test('shipped catalog v7: Copilot gets --deny-tool=read and --disable-builtin-mcps', () {
    final catalog = kit.shippedHelpersCatalog;
    expect(catalog.version, greaterThanOrEqualTo(7));
    final argv = narratorHelperArgvTemplate('copilot', catalog: catalog);
    expect(argv, isNotNull);
    expect(argv, containsAll(['--deny-tool=read', '--disable-builtin-mcps']));
    expect(argv, isNot(contains('--allow-all-tools')));
  });
}
