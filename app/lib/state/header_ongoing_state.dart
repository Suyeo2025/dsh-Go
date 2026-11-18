// What the chat header says when the conversation's own turn is over but work
// under it still runs: the subagent conversations of its tree that run, and
// the background jobs this conversation still has going (`job/list`).
//
// DSH Web's session header carries the same two facts next to the title
// (`dsh-client-ui-subagent`'s catalog chip and `dsh-client-ui-jobs`' list
// action); the app's status line under the title says them in words, so a
// conversation whose root turn has answered does not read as idle while a
// subagent or a background job still works.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'agents_state.dart';
import 'features_state.dart';

/// Running subagent conversations under [sessionId] and its live background
/// jobs. Equal values are not rebuilt.
class HeaderOngoing {
  const HeaderOngoing({this.subagents = 0, this.jobs = 0});

  static const none = HeaderOngoing();

  /// Descendant conversations that run (the whole lineage, not only the
  /// direct children: a workflow's members hang under their own agents).
  final int subagents;

  /// Jobs of this conversation with status `running` or `stopping`.
  final int jobs;

  bool get any => subagents > 0 || jobs > 0;

  @override
  bool operator ==(Object other) => other is HeaderOngoing && other.subagents == subagents && other.jobs == jobs;

  @override
  int get hashCode => Object.hash(subagents, jobs);

  @override
  String toString() => 'HeaderOngoing(subagents: $subagents, jobs: $jobs)';
}

/// The counts behind the header status line and the jobs capsule.
final headerOngoingProvider = Provider.autoDispose.family<HeaderOngoing, String>((ref, sessionId) {
  final lineage = ref.watch(subagentLineageProvider(sessionId));
  var subagents = 0;
  for (final node in lineage) {
    for (final descendant in node.flattened) {
      if (descendant.running) subagents++;
    }
  }
  final jobs = ref.watch(jobsProvider(sessionId).select((value) => value.value?.where((job) => job.live).length ?? 0));
  return HeaderOngoing(subagents: subagents, jobs: jobs);
});

/// The status line's words while work under the conversation goes on; null
/// when nothing does.
///
/// One word whatever it is, as DSH Web's session row says 运行中 with the
/// subagent count beside it: the header's capsules carry what and how many,
/// and a long compound label would leave the title pill too narrow to say it
/// whole on a phone.
String? headerOngoingLabel(HeaderOngoing ongoing) => ongoing.any ? appL10n.commonInProgress : null;
