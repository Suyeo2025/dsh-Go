// iOS direct hosts: a build without the on-device engine asks on first run
// how to reach a host (Google sign-in suggested) and has no 本机; the iOS
// remote page leads with direct hosts, and the add form splits a pasted
// launch link. Android keeps its pages. (Since the upstream merge iOS has the
// engine too: the remote-only setup and the missing 本机 follow
// `LocalRuntimeState.available`, not the platform.)

import 'dart:convert';

import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/remote/direct/direct_google_sign_in.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/onboarding/onboarding_flow.dart';
import 'package:dsh_app/ui/onboarding/remote_only_setup.dart';
import 'package:dsh_app/ui/remote/direct_host_form.dart';
import 'package:dsh_app/ui/remote/host_switcher.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';

const _direct = DirectHostConfig(id: 'direct-1', name: '我的服务器', baseUrl: 'https://dsh.example.com');

/// A build without the on-device engine: loaded, nothing to run.
const _noEngine = LocalRuntimeState(loaded: true, available: false);

void main() {
  late MemorySecretStore secrets;
  var linkStatus = HostLinkStatus.idle;
  var runtime = const LocalRuntimeState(loaded: true, status: runningStatus);
  WebAuthenticator auth = (_, _) async => throw const DirectSignInException(DirectSignInFailure.unsupported);

  setUp(() {
    secrets = MemorySecretStore();
    linkStatus = HostLinkStatus.idle;
    runtime = const LocalRuntimeState(loaded: true, status: runningStatus);
    SharedPreferences.setMockInitialValues({
      HostsController.directPrefsKey: jsonEncode([_direct.toJson()]),
    });
  });
  tearDown(() => debugIosOverride = null);

  List<Override> overrides() => [
    secretStoreProvider.overrideWithValue(secrets),
    networkKicksProvider.overrideWithValue(const Stream.empty()),
    relayBackendProvider.overrideWithValue(FakeRelayBackend()),
    hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(linkStatus)),
    directWebAuthenticatorProvider.overrideWith((ref) => auth),
    urlOpenerProvider.overrideWithValue((_) async => true),
    localRuntimeProvider.overrideWith(() => FakeRuntime(runtime)),
  ];

  Future<void> pump(WidgetTester tester, Widget home, {Size size = const Size(390, 844), double scale = 1}) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = size * 2;
    tester.view.padding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
    tester.view.viewPadding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(goldenApp(home: home, brightness: Brightness.light, overrides: overrides()));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('no engine (iOS) first run: no 本机, other ways open the host list, direct opens the form', (
    tester,
  ) async {
    debugIosOverride = true;
    runtime = _noEngine;
    var other = 0;
    await pump(
      tester,
      OnboardingFlow(
        step: OnboardingStep.runtime,
        chooseRuntime: true,
        onWelcomeDone: () {},
        onRuntimeDone: () {},
        onKeyDone: () {},
        onRemote: () => other++,
        onRemoteConnected: () {},
      ),
    );
    expect(find.byType(RemoteOnlySetupView), findsOneWidget);
    expect(find.text('本机'), findsNothing, reason: 'no 「本机」 choice without an engine');
    expect(find.text('推荐'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('remote-only-other')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-only-continue')));
    await tester.pump();
    expect(other, 1);

    await tester.tap(find.byKey(const ValueKey('remote-only-direct')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-only-continue')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(DirectHostFormPage), findsOneWidget);
  });

  testWidgets('no engine (iOS) first run: Google sign-in comes first and opens the sign-in-only form', (tester) async {
    debugIosOverride = true;
    runtime = _noEngine;
    await pump(
      tester,
      OnboardingFlow(
        step: OnboardingStep.runtime,
        chooseRuntime: true,
        onWelcomeDone: () {},
        onRuntimeDone: () {},
        onKeyDone: () {},
        onRemote: () {},
        onRemoteConnected: () {},
      ),
    );
    final google = tester.getTopLeft(find.byKey(const ValueKey('remote-only-google'))).dy;
    expect(google, lessThan(tester.getTopLeft(find.byKey(const ValueKey('remote-only-direct'))).dy));
    await tester.tap(find.byKey(const ValueKey('remote-only-continue')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(DirectHostFormPage), findsOneWidget);
    expect(find.byKey(const ValueKey('direct-google')), findsOneWidget);
    expect(find.byKey(const ValueKey('direct-url')), findsNothing);
  });

  testWidgets('a stale token on a Google-gated host offers 用 Google 重新登录, which renews it', (tester) async {
    debugIosOverride = true;
    final gated = _direct.copyWith(signInUrl: () => 'https://gate.example.com');
    SharedPreferences.setMockInitialValues({
      HostsController.directPrefsKey: jsonEncode([gated.toJson()]),
      ActiveHostController.prefsKey: const HostRef.direct('direct-1').encode(),
    });
    secrets.values[DirectSecrets.tokenKey('direct-1')] = 'old-fake';
    secrets.values[DirectSecrets.cookieKey('direct-1')] = '{"name":"dsh-auth-x","value":"v1.old","authority":"x"}';
    linkStatus = const HostLinkStatus(
      HostLinkPhase.failed,
      error: HostLinkError(HostLinkErrorKind.authFailed, '启动 token 已失效'),
    );
    Uri? asked;
    auth = (url, _) async {
      asked = url;
      return Uri(
        scheme: 'dshgo-auth',
        host: 'auth',
        queryParameters: {
          'state': url.queryParameters['state']!,
          'token': 'new-fake',
          'base': 'https://dsh.example.com',
        },
      ).toString();
    };
    await pump(tester, const RemoteScreen());
    final button = find.text('用 Google 重新登录');
    expect(button, findsOneWidget);
    await tester.tap(button);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(asked!.origin, 'https://gate.example.com');
    expect(secrets.values[DirectSecrets.tokenKey('direct-1')], 'new-fake');
    expect(secrets.values.containsKey(DirectSecrets.cookieKey('direct-1')), isFalse);
  });

  testWidgets('the add form splits a pasted launch link and requires a URL', (tester) async {
    debugIosOverride = true;
    await pump(tester, const DirectHostFormPage());
    await tester.enterText(find.byKey(const ValueKey('direct-token')), 'https://dsh.example.com/?token=fake-token-1');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    final url = tester.widget<TextField>(find.byKey(const ValueKey('direct-url'))).controller!.text;
    final token = tester.widget<TextField>(find.byKey(const ValueKey('direct-token'))).controller!.text;
    expect(url, 'https://dsh.example.com');
    expect(token, 'fake-token-1');

    await tester.enterText(find.byKey(const ValueKey('direct-url')), '');
    await tester.tap(find.byKey(const ValueKey('direct-save')));
    await tester.pump();
    expect(find.text('填写主机网址'), findsOneWidget);
  });

  testWidgets('paste opens a prefilled review form without auto-connecting', (tester) async {
    var clipboardReads = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        clipboardReads++;
        return {'text': 'https://paste.example.com/?token=paste-token-1'};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    debugIosOverride = true;
    var connected = false;
    await pump(
      tester,
      RemoteOnlySetupView(onOther: _noop, onConnected: () => connected = true),
      size: const Size(844, 390),
      scale: 3,
    );
    expect(clipboardReads, 0, reason: 'the clipboard is not read before an explicit tap');
    expect(tester.takeException(), isNull);
    expect(
      find.byType(DirectHostFormPage),
      findsNothing,
      reason: 'the clipboard is not followed before an explicit tap',
    );

    final paste = find.byKey(const ValueKey('remote-only-paste-link'));
    await tester.ensureVisible(paste);
    await tester.pump();
    await tester.tap(paste);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(clipboardReads, 1);
    expect(find.byType(DirectHostFormPage), findsOneWidget);
    final formScroll = find.byType(Scrollable).first;
    final urlField = find.byKey(const ValueKey('direct-url'));
    await tester.scrollUntilVisible(urlField, 200, scrollable: formScroll);
    expect(tester.widget<TextField>(urlField).controller!.text, 'https://paste.example.com');
    final tokenField = find.byKey(const ValueKey('direct-token'));
    await tester.scrollUntilVisible(tokenField, 200, scrollable: formScroll);
    expect(tester.widget<TextField>(tokenField).controller!.text, 'paste-token-1');
    expect(connected, isFalse, reason: 'pasting opens review; it neither saves nor connects');
    expect(tester.takeException(), isNull);
    final save = find.byKey(const ValueKey('direct-save'));
    expect(save, findsOneWidget);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull, reason: 'the review form can be explicitly saved');
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('plain HTTP warns on public hosts but not local/private hosts', (tester) async {
    debugIosOverride = true;
    await pump(tester, const DirectHostFormPage());
    final url = find.byKey(const ValueKey('direct-url'));
    for (final host in [
      'http://dsh.example.com',
      'http://8.8.8.8',
      'http://fc.example.com',
      'http://fe80.example.com',
      'http://localhost.example.com',
      'http://x.local.evil',
      'http://[2001:4860:4860::8888]',
    ]) {
      await tester.enterText(url, host);
      await tester.pump();
      expect(find.textContaining('HTTP'), findsOneWidget, reason: host);
    }
    for (final host in [
      'http://localhost',
      'http://printer.local',
      'http://127.0.0.1',
      'http://10.0.0.4',
      'http://172.20.0.4',
      'http://192.168.1.2',
      'http://100.64.1.2',
      'http://100.127.255.254',
      'http://[::1]',
      'http://[fc00::1]',
      'http://[fd12:3456::1]',
      'http://[fe80::1]',
    ]) {
      await tester.enterText(url, host);
      await tester.pump();
      expect(find.textContaining('HTTP'), findsNothing, reason: host);
    }
  });

  testWidgets('iOS remote page and host sheet list direct hosts; no 本机 without an engine', (tester) async {
    debugIosOverride = true;
    runtime = _noEngine;
    await pump(tester, const RemoteScreen());
    expect(find.text('直连 URL'), findsOneWidget);
    expect(find.text('我的服务器'), findsOneWidget);
    expect(find.byKey(const ValueKey('add-direct-host')), findsOneWidget);

    await pump(tester, const Scaffold(body: HostSheet(onManage: _noop)));
    expect(find.text('我的服务器'), findsOneWidget);
    expect(find.text('直连 · dsh.example.com'), findsOneWidget);
    expect(find.byKey(const ValueKey('host-row-local-local')), findsNothing);
  });

  testWidgets('iOS with the engine: the host sheet has 本机 beside the direct host', (tester) async {
    debugIosOverride = true;
    await pump(tester, const Scaffold(body: HostSheet(onManage: _noop)));
    expect(find.byKey(const ValueKey('host-row-local-local')), findsOneWidget);
    expect(find.text('直连 · dsh.example.com'), findsOneWidget);
  });

  testWidgets('Android keeps its remote page and host sheet', (tester) async {
    debugIosOverride = false;
    SharedPreferences.setMockInitialValues({});
    await pump(tester, const RemoteScreen());
    expect(find.text('直连 URL'), findsNothing);
    await pump(tester, const Scaffold(body: HostSheet(onManage: _noop)));
    expect(find.byKey(const ValueKey('host-row-local-local')), findsOneWidget);
  });
}

void _noop() {}
