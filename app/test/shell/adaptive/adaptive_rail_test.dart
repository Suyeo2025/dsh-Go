import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart' show RuntimePhase, RuntimeStatus;
import 'package:dsh_app/state/connection_state.dart' show hostNameProvider;
import 'package:dsh_app/state/hosts_state.dart' show ActiveHostController, HostKind, HostRef, activeHostProvider;
import 'package:dsh_app/state/workspaces_state.dart' show selectedWorkspaceProvider;
import 'package:dsh_app/ui/remote/host_status.dart' show hostKindIcon;
import 'package:dsh_app/ui/shell/adaptive/adaptive_rail.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../chat/support/harness.dart';

void main() {
  testWidgets('host long-press names the host and workspace; web has a distinct icon', (tester) async {
    final host = HostRef.local;
    await tester.pumpWidget(
      testApp(
        const AdaptiveRail(
          onMenu: _noop,
          menuTooltip: 'Chats',
          onSearch: _noop,
          onHost: _noop,
          onWeb: _noop,
          onSettings: _noop,
        ),
        overrides: [
          activeHostProvider.overrideWith(ActiveHostController.new),
          hostNameProvider(host).overrideWithValue('Full Computer Name'),
          selectedWorkspaceProvider.overrideWithValue(
            const Workspace(
              workspaceId: 'w1',
              path: '/work/client-app',
              title: 'Client App',
              sessionIds: [],
            ),
          ),
          localRuntimeProvider.overrideWith(StaticRuntime.new),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('rail-host')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Full Computer Name'), findsOneWidget);
    expect(find.textContaining('Client App'), findsOneWidget);
    expect(hostKindIcon(HostKind.direct), isNot(AppIcons.browser));
    expect(tester.takeException(), isNull);
  });
}

void _noop() {}

class StaticRuntime extends LocalRuntimeController {
  @override
  LocalRuntimeState build() =>
      const LocalRuntimeState(loaded: true, status: RuntimeStatus(phase: RuntimePhase.running));
}
