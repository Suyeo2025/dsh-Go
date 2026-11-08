// A workspace's group header in the drawer's workspace tree, and the line an
// empty group shows.

import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'folder_header.dart';
import 'session_tile.dart';

/// The workspace's glyph on the 20 line, its title, how many conversations
/// it lists and how many run, and a chevron that turns as it opens. Same
/// 44 height and 10 edges as a conversation row. Tap: fold or unfold. Open,
/// it offers + (a new conversation there) and ⋯ (rename, remove), as on DSH
/// Web. [indent]: how deep it is nested (按工作区树).
class WorkspaceHeader extends StatelessWidget {
  const WorkspaceHeader({
    super.key,
    required this.title,
    required this.count,
    required this.running,
    required this.collapsed,
    required this.onTap,
    this.indent = 0,
    this.onNewChat,
    this.onMore,
  });

  final String title;
  final int count;
  final int running;
  final bool collapsed;
  final VoidCallback onTap;
  final double indent;
  final VoidCallback? onNewChat;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final small = AppType.tabular(theme.textTheme.bodySmall!.copyWith(color: colors.textTertiary));
    final keys = [
      if (onNewChat case final onNewChat?)
        _HeaderKey(
          key: const ValueKey('ws-new-chat'),
          icon: AppIcons.add,
          tooltip: l10n.smUiWorkspaceNewChat,
          onPressed: onNewChat,
        ),
      if (onMore case final onMore?)
        _HeaderKey(
          key: const ValueKey('ws-more'),
          icon: AppIcons.more,
          tooltip: l10n.smUiWorkspaceMore,
          onPressed: onMore,
        ),
    ];
    final header = Semantics(
      button: true,
      expanded: !collapsed,
      label: [
        l10n.smUiWorkspaceSemantics(title, count),
        if (running > 0) l10n.smUiWorkspaceRunning(running),
      ].join(l10n.shellSemanticsSeparator),
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          customBorder: Squircle.border(AppShape.md),
          child: SizedBox(
            height: SessionTile.height,
            child: Padding(
              padding: EdgeInsets.only(left: 10 + indent, right: 10),
              child: Row(
                children: [
                  Icon(AppIcons.workspace, size: DrawerFolderHeader.mark, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: SessionTile.folderIndent - DrawerFolderHeader.mark),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        height: 1.4,
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('$count', style: small),
                  if (running > 0) ...[
                    Text(' · ', style: small),
                    Text(l10n.smUiWorkspaceRunning(running), style: small.copyWith(color: theme.colorScheme.primary)),
                  ],
                  const SizedBox(width: 4),
                  if (keys.isNotEmpty) const SizedBox(width: 2 * _HeaderKey.size),
                  Transform.translate(
                    offset: const Offset(DrawerFolderHeader.chevronNudge, 0),
                    child: AnimatedRotation(
                      turns: collapsed ? -0.25 : 0,
                      duration: AppMotion.of(context, AppMotion.collapse),
                      curve: AppMotion.collapseCurve,
                      child: Icon(AppIcons.expand, size: 18, color: colors.textTertiary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (keys.isEmpty) return header;
    // The keys sit over the header's room for them, outside its semantics.
    return Stack(
      children: [
        header,
        Positioned(
          // Over the room left for them, left of the chevron.
          right: 10 + 18,
          top: 0,
          bottom: 0,
          child: Row(mainAxisSize: MainAxisSize.min, children: keys),
        ),
      ],
    );
  }
}

class _HeaderKey extends StatelessWidget {
  const _HeaderKey({super.key, required this.icon, required this.tooltip, required this.onPressed});

  static const size = 30.0;

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: 16, color: DshColors.of(context).textTertiary),
    style: IconButton.styleFrom(
      minimumSize: const Size.square(size),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    constraints: const BoxConstraints.tightFor(width: size, height: size),
  );
}

/// 工作区, above the workspace groups, with 添加工作区 (as DSH Web's section
/// heading).
class WorkspacesHeading extends StatelessWidget {
  const WorkspacesHeading({super.key, this.onAdd});

  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 2, 0),
      child: SizedBox(
        height: 30,
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(l10n.remoteWorkspace, style: AppType.eyebrow(color: DshColors.of(context).textTertiary)),
              ),
            ),
            if (onAdd case final onAdd?)
              _HeaderKey(
                key: const ValueKey('ws-add'),
                icon: AppIcons.add,
                tooltip: l10n.remoteWorkspaceAdd,
                onPressed: onAdd,
              ),
          ],
        ),
      ),
    );
  }
}

/// 展开其余 N 个对话 / 收起 under a group that shows only some of its rows.
class GroupMoreLine extends StatelessWidget {
  const GroupMoreLine({super.key, required this.label, required this.onTap, this.indent = 0});

  final String label;
  final VoidCallback onTap;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: indent),
        child: TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            foregroundColor: theme.colorScheme.primary,
            textStyle: theme.textTheme.bodySmall,
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

/// An open workspace group with nothing in it: says so, and offers 新对话 in it.
class WorkspaceEmptyLine extends StatelessWidget {
  const WorkspaceEmptyLine({super.key, this.onNewChat, this.indent = 0});

  final VoidCallback? onNewChat;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SizedBox(
      height: 40,
      child: Padding(
        padding: EdgeInsets.only(left: 10 + SessionTile.folderIndent + indent, right: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                l10n.smUiWorkspaceEmpty,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
              ),
            ),
            if (onNewChat != null)
              TextButton(
                onPressed: onNewChat,
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                child: Text(l10n.commonNewChat),
              ),
          ],
        ),
      ),
    );
  }
}
