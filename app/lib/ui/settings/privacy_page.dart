// 隐私与分享: what leaves this phone — the links you shared, a configuration
// to share, anonymous usage statistics, and (when the host has it) the chat
// log upload to DeepSeek.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/engine_settings_state.dart';
import '../../state/privacy_state.dart';
import '../../platform/platform_caps.dart';
import '../engine_settings/namespace_copy.dart';
import '../engine_settings/schema_form.dart';
import '../share_code/profile_share_sheet.dart';
import '../share_hosted/hosted_links_tile.dart';
import '../shell/page_frame.dart';
import 'settings_widgets.dart';
import 'usage_stats_section.dart';

class PrivacyPage extends ConsumerWidget {
  const PrivacyPage({super.key});

  static const logNamespace = 'session-log-deepseek';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final engine = ref.watch(engineSettingsProvider).value;
    return AppPage.list(
      title: l10n.hubPrivacy,
      children: [
        if (isRemoteOnlyPlatform) ...[
          SettingsSection(
            title: l10n.privacyIosSection,
            children: [
              SettingsSwitchTile(
                title: l10n.privacyIosBackgroundMask,
                subtitle: l10n.privacyIosBackgroundMaskHint,
                value: ref.watch(privacyProvider.select((p) => p.backgroundMask)),
                onChanged: ref.read(privacyProvider.notifier).setBackgroundMask,
              ),
              SettingsSwitchTile(
                title: l10n.privacyIosHideTitles,
                subtitle: l10n.privacyIosHideTitlesHint,
                value: ref.watch(privacyProvider.select((p) => p.hideSessionTitles)),
                onChanged: ref.read(privacyProvider.notifier).setHideSessionTitles,
              ),
              SettingsSwitchTile(
                title: l10n.privacyIosAppLock,
                subtitle: l10n.privacyIosAppLockHint,
                value: ref.watch(privacyProvider.select((p) => p.appLock)),
                onChanged: (enabled) async {
                  final applied = await ref.read(privacyProvider.notifier).setAppLock(enabled);
                  if (!context.mounted || applied || !enabled) return;
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.privacyIosAppLockUnavailable)));
                },
              ),
            ],
          ),
        ],
        SettingsSection(
          title: l10n.hubPrivacySharing,
          children: [
            const HostedLinksSettingsTile(icon: false),
            SettingsTile(spot: Spots.shareConfig, onTap: () => unawaited(showShareProfileSheet(context))),
          ],
        ),
        const UsageStatsSection(),
        if (engine != null && engine.served(logNamespace))
          ...schemaFormGroups([
            SchemaFormSection(
              title: l10n.engineGeneralData,
              fields: [
                SchemaFieldSpec(logNamespace, const ['enabled'], copy: copyOf(logNamespace, const ['enabled'])),
              ],
            ),
          ], settings: engine),
      ],
    );
  }
}
