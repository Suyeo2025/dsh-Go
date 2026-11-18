// What stays iOS-specific after the upstream merge: upstream's native layer
// now answers `dsh/voice`, `dsh/files` and `dsh/media` on iOS (the Dart
// stand-ins are gone), so this covers the fork's own wording and behaviour:
// dictation through the Host's model behaving as on Android, the Files app
// path, islands on direct hosts. `flutter test` reports Android, so each iOS test flips
// platform_caps.dart's switch back afterwards.

import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/chat/voice/voice_bridge.dart';
import 'package:dsh_app/ui/chat/voice/voice_controller.dart';
import 'package:dsh_app/ui/plugins/islands/island_gate.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/composer_fakes.dart';

void _asIos() {
  debugIosOverride = true;
  addTearDown(() => debugIosOverride = null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Dictation is upstream's (`dsh/voice` answers on iOS): the fork's old
  // "host model not ready still shows the mic" behaviour is gone, and iOS
  // behaves exactly as Android.
  group('dictation through the Host', () {
    testWidgets('iOS: a host whose model is not ready keeps the mic hidden, as on Android', (tester) async {
      _asIos();
      final client = DshClient.withCarrier(
        FakeRpcCarrier({'speech/catalog': (_) => readySpeechCatalog(phase: 'unprepared')}),
      );
      final bridge = FakeVoiceBridge(caps: const VoiceCapabilities(recognizer: false, recorder: true));
      final input = TextEditingController();
      final voice = VoiceInputController(input: input, bridge: bridge, client: () => client, observeLifecycle: false);
      addTearDown(voice.dispose);
      addTearDown(input.dispose);
      await voice.refresh();
      expect(voice.available, isFalse);
    });

    testWidgets('iOS: a ready host model records as on Android', (tester) async {
      _asIos();
      final client = DshClient.withCarrier(FakeRpcCarrier({'speech/catalog': (_) => readySpeechCatalog()}));
      final bridge = FakeVoiceBridge(caps: const VoiceCapabilities(recognizer: false, recorder: true));
      final input = TextEditingController();
      final voice = VoiceInputController(input: input, bridge: bridge, client: () => client, observeLifecycle: false);
      addTearDown(voice.dispose);
      addTearDown(input.dispose);
      await voice.refresh();
      expect(voice.engineReady, isTrue);
      await voice.start();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(bridge.calls.where((c) => c.startsWith('recorder:')), hasLength(1));
      expect(voice.phase, VoicePhase.listening);
      await voice.cancel();
    });
  });

  group('files on iOS', () {
    // The native side copies into the app's Documents and answers `DSH Go/<name>`.
    Future<String> save(String answer) async {
      const channel = MethodChannel('test/dsh/files');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => answer);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return const FilesChannel(channel)
          .saveToDownloads('/cache/report.pdf', name: 'report.pdf', mime: 'application/pdf');
    }

    test('a saved file is said as where the Files app shows it', () async {
      _asIos();
      expect(await save('DSH Go/report (2).pdf'), '「文件」App › DSH Go › report (2).pdf');
    });

    test('Android keeps the path it is given', () async {
      expect(await save('Download/DSH-Go/report.pdf'), 'Download/DSH-Go/report.pdf');
      expect(await save('DSH Go/report.pdf'), 'DSH Go/report.pdf');
    });
  });

  group('islands on direct hosts', () {
    test('allowed like SSH; the page is the base URL without query', () {
      expect(islandHostAllowed(HostKind.direct), isTrue);
      expect(directIslandUri(Uri.parse('https://dsh.example.com')).toString(), 'https://dsh.example.com/');
      expect(directIslandUri(Uri.parse('http://10.0.0.2:3080/dsh')).toString(), 'http://10.0.0.2:3080/dsh');
    });
  });
}
