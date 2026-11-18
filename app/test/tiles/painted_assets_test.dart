import 'dart:io';

import 'package:dsh_app/ui/common/feature_tile.dart';
import 'package:dsh_app/wallpaper/builtin_wallpaper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every painted tile style has a master for every feature', () {
    for (final style in TileStyle.values.where((s) => s.painted)) {
      for (final kind in FeatureKind.values) {
        expect(File(GlassTint.asset(kind, style)).existsSync(), isTrue, reason: '${style.name}/${kind.name}');
      }
    }
  });

  test('every built-in wallpaper ships with its thumbnail', () {
    for (final w in BuiltinWallpaper.values) {
      expect(File(w.asset).existsSync(), isTrue, reason: w.asset);
      expect(File(w.thumb).existsSync(), isTrue, reason: w.thumb);
    }
  });
}
