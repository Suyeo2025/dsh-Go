import 'dart:convert';

import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Shared folders (plugins/session-folders, DSH Web) take names of up to 64
  // code points ([DrawerViewController.maxName]); the app cuts whole characters only.
  final cases = [
    (
      name: 'create retains a legal 64-code-point folder name',
      rename: false,
      value: '${'a' * 63}🙂',
      expected: '${'a' * 63}🙂',
    ),
    (
      name: 'rename retains a legal 64-code-point folder name',
      rename: true,
      value: '${'a' * 63}🙂',
      expected: '${'a' * 63}🙂',
    ),
    (name: 'exactly 64 ASCII characters still persist unchanged', rename: false, value: 'a' * 64, expected: 'a' * 64),
    (
      name: 'trim preserves a combining sequence that ends at the limit',
      rename: false,
      value: '  ${'a' * 62}e\u0301  ',
      expected: '${'a' * 62}e\u0301',
    ),
    (
      name: 'rename preserves a ZWJ character that ends at the limit',
      rename: true,
      value: '${'a' * 61}👩‍💻',
      expected: '${'a' * 61}👩‍💻',
    ),
    (
      name: 'a character that would cross the limit is dropped whole',
      rename: false,
      value: '${'a' * 62}👩‍💻',
      expected: 'a' * 62,
    ),
    (
      name: 'past the limit keeps exactly the first complete characters',
      rename: false,
      value: '${'a' * 63}🙂z',
      expected: '${'a' * 63}🙂',
    ),
  ];
  for (final entry in cases) {
    test(entry.name, () async {
      final first = ProviderContainer();
      final view = first.read(drawerViewProvider.notifier);
      await view.ready();
      final id = (await view.createFolder(entry.rename ? 'original' : entry.value))!;
      if (entry.rename) await view.updateFolder(id, name: entry.value);
      final inMemory = first.read(drawerViewProvider).byId(id)!.name;
      final prefs = await SharedPreferences.getInstance();
      final saved = DrawerView.fromJson(jsonDecode(prefs.getString('drawer.view.local.local')!)).byId(id)!.name;
      first.dispose();
      final second = ProviderContainer();
      addTearDown(second.dispose);
      await second.read(drawerViewProvider.notifier).ready();
      final restored = second.read(drawerViewProvider).byId(id)!.name;
      debugPrintSynchronously(
        jsonEncode({
          'case': entry.name,
          'inputUnits': entry.value.codeUnits,
          'memoryUnits': inMemory.codeUnits,
          'savedUnits': saved.codeUnits,
          'restoredUnits': restored.codeUnits,
        }),
      );
      expect([inMemory, saved, restored], [entry.expected, entry.expected, entry.expected]);
    });
  }
}
