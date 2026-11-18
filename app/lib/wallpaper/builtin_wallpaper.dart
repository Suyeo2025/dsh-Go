// 内置壁纸：随 App 打包的几张图（assets/wallpapers/<file>.jpg，各带一张 -thumb 小图）。
// 选中一张就照「自定义壁纸」那条路导入一份拷贝（CustomWallpaperController.chooseBuiltin），
// 之后取景、模糊、提亮/压暗都和自己的照片一样调。

import '../l10n/l10n.dart';

/// A wallpaper that comes with the app.
enum BuiltinWallpaper {
  mistSea('mist-sea'),
  deepOcean('deep-ocean'),
  liquidGlass('liquid-glass'),
  aurora('aurora');

  const BuiltinWallpaper(this.file);

  /// The file name in assets/wallpapers/, without extension.
  final String file;

  String get asset => 'assets/wallpapers/$file.jpg';

  /// A small copy for the picker.
  String get thumb => 'assets/wallpapers/$file-thumb.jpg';

  String get label => switch (this) {
    mistSea => appL10n.wallpaperBuiltinMistSea,
    deepOcean => appL10n.wallpaperBuiltinDeepOcean,
    liquidGlass => appL10n.wallpaperBuiltinLiquidGlass,
    aurora => appL10n.wallpaperBuiltinAurora,
  };
}
