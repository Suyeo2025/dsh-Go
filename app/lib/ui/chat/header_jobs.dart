// The chat header's background-jobs piece: how many of the conversation's
// background jobs still run, a breathing dot while any does, and the way into
// its job list. DSH Web mounts the same action in its session header
// (`dsh-client-ui-jobs`), right after the subagent catalog chip; here the
// count sits between the agents capsule and the model chip.
//
// Only live jobs take the header. A settled job is still listed in 全部功能 ›
// 后台任务 with its output, so an ended run does not keep a capsule in the
// bar for the rest of the engine's life.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/features_state.dart' show jobsProvider;
import '../common/status_dot.dart';
import '../features/jobs_page.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

class HeaderJobsKey extends ConsumerWidget {
  const HeaderJobsKey({super.key, required this.sessionId});

  final String sessionId;

  /// Between this piece and the one before it.
  static const gap = 8.0;

  static const height = 44.0;
  static const padding = 12.0;
  static const glyph = 18.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(
      jobsProvider(sessionId).select((value) => value.value?.where((job) => job.live).length ?? 0),
    );
    if (live == 0) return const SizedBox.shrink();
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final label = l10n.chatJobsRunningCount(live);
    final mark = SizedBox.square(
      dimension: glyph,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Center(
            child: Icon(AppIcons.jobs, size: glyph, color: theme.colorScheme.onSurface),
          ),
          // The same corner dot the agents capsule wears while one of them
          // runs: this piece is only here while something does.
          Positioned(top: -2, right: -3, child: const StatusDot(tone: StatusTone.busy, size: 7)),
        ],
      ),
    );
    void open() {
      HapticFeedback.selectionClick();
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => JobsPage(sessionId: sessionId)));
    }

    return Padding(
      padding: const EdgeInsets.only(left: gap),
      child: Tooltip(
        message: label,
        child: Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: GlassSurface(
            tier: GlassTier.chrome,
            stadium: true,
            grouped: true,
            onTap: open,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: height, minWidth: height),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: padding),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    mark,
                    const SizedBox(width: 6),
                    Text(
                      '$live',
                      style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(fontSize: 13, height: 1.2)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
