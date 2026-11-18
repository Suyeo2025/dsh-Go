import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/state/privacy_state.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/shell/drawer/session_tile.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('SessionTile masks only non-current titles and semantics in privacy mode', (tester) async {
    const privacyChannel = MethodChannel('dsh/privacy');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      privacyChannel,
      (_) async => null,
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(privacyChannel, null);
    });
    final previousOverride = debugRemoteOnlyOverride;
    debugRemoteOnlyOverride = true;
    addTearDown(() => debugRemoteOnlyOverride = previousOverride);

    for (final hideTitles in [false, true]) {
      for (final current in [false, true]) {
        SharedPreferences.setMockInitialValues({'privacy_hide_session_titles_v1': hideTitles});
        final container = ProviderContainer();
        container.read(privacyProvider);
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildLightTheme(),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: Scaffold(
                body: SessionTile(
                  title: 'Private session',
                  running: false,
                  current: current,
                  onTap: () {},
                  onLongPress: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final shouldMask = hideTitles && !current;
        expect(find.text(shouldMask ? '•••' : 'Private session'), findsOneWidget);
        expect(tester.getSemantics(find.byType(SessionTile)).label, shouldMask ? '•••' : 'Private session');
        container.dispose();
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  test('privacy settings default safely and persist title masking', () async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(privacyProvider).backgroundMask, isTrue);
    expect(container.read(privacyProvider).hideSessionTitles, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(container.read(privacyProvider).loaded, isTrue);

    await container.read(privacyProvider.notifier).setHideSessionTitles(true);
    expect(container.read(privacyProvider).hideSessionTitles, isTrue);
    expect(SharedPreferences.getInstance().then((prefs) => prefs.getBool('privacy_hide_session_titles_v1')), completion(isTrue));
  });

  testWidgets('title privacy switch updates state and masks the title', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => SettingsSwitchTile(
                title: 'Hide session titles',
                value: ref.watch(privacyProvider.select((settings) => settings.hideSessionTitles)),
                onChanged: (enabled) => ref.read(privacyProvider.notifier).setHideSessionTitles(enabled),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(container.read(privacyProvider).hideSessionTitles, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    final hidden = container.read(privacyProvider).hideSessionTitles;
    expect(hidden, isTrue);
    expect(privacyMaskedTitle(hidden, 'Planning'), '•••');
  });

  group('privacyMaskedTitle', () {
    test('keeps the title visible when privacy mode is off', () {
      expect(privacyMaskedTitle(false, 'Planning'), 'Planning');
    });

    test('masks the title without exposing its contents', () {
      expect(privacyMaskedTitle(true, 'Planning'), '•••');
    });
  });
}
