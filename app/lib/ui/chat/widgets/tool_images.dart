import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/artifact_files.dart';
import '../../../state/attachments.dart';
import '../../../state/sessions_state.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../artifact_preview.dart' show ImageViewerPage;
import '../render/markdown_image.dart' show MarkdownImageScope, imageErrorText;
import '../tool_view.dart';

/// Tool results use the same session scope as replies, including subagent chats.
/// Providers are watched only while the details subtree is expanded.
class ToolImages extends ConsumerWidget {
  const ToolImages({super.key, required this.view});

  final ToolView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionId = MarkdownImageScope.maybeOf(context)?.sessionId ?? ref.watch(currentSessionProvider);
    final sources = <({String name, ImageProvider? image, Object? error})>[];
    for (final attachment in view.images) {
      ImageProvider? image;
      Object? error;
      if (sessionId != null && attachment.attachmentId.isNotEmpty && (attachment.bytes ?? 0) <= maxThumbnailBytes) {
        final read = ref.watch(sessionImageProvider(SessionImageRef(sessionId, attachment)));
        error = read.error;
        final bytes = read.value;
        if (bytes != null && bytes.length <= maxThumbnailBytes) image = MemoryImage(bytes);
      }
      sources.add((name: attachment.name ?? context.l10n.chatFile, image: image, error: error));
    }
    if (view.imagePath case final path?) {
      final image = sessionId == null ? null : ref.watch(artifactThumbnailProvider((sessionId, path))).value;
      sources.add((name: path.split('/').last, image: image, error: null));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cellWidth = sources.length > 1 ? (width - 8) / 2 : width;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final source in sources)
              SizedBox(
                width: cellWidth,
                height: 144,
                child: _Thumbnail(name: source.name, image: source.image, error: source.error),
              ),
          ],
        );
      },
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.name, required this.image, this.error});

  final String name;
  final ImageProvider? image;

  /// Why the picture is missing; null while it is merely still being read.
  /// A failed read says so instead of sitting in the loading box forever.
  final Object? error;

  @override
  Widget build(BuildContext context) {
    final dsh = DshColors.of(context);
    final failure = error;
    Widget placeholder() => Center(
      child: failure == null
          ? Icon(AppIcons.image, size: 24, color: dsh.textTertiary)
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.imageBroken, size: 22, color: dsh.textTertiary),
                  const SizedBox(height: 6),
                  Text(
                    imageErrorText(failure),
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: dsh.textTertiary, height: 1.3),
                  ),
                ],
              ),
            ),
    );
    final provider = image;
    return Semantics(
      image: true,
      label: name,
      // A framed tile one step off the well, so letterboxed and missing
      // images keep the same geometry as loaded ones.
      child: DecoratedBox(
        decoration: ShapeDecoration(color: dsh.codeWellHeader, shape: Squircle.border(AppShape.sm)),
        position: DecorationPosition.background,
        child: DecoratedBox(
          decoration: ShapeDecoration(shape: AppShape.outlined(dsh.codeWellBorder, radius: AppShape.sm, width: 0.5)),
          position: DecorationPosition.foreground,
          child: Squircle.clip(
            radius: AppShape.sm,
            child: provider == null
                ? placeholder()
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final dpr = MediaQuery.devicePixelRatioOf(context);
                      return Center(
                        child: Squircle.clip(
                          radius: AppShape.sm,
                          child: Image(
                            image: ResizeImage(
                              provider,
                              width: (constraints.maxWidth * dpr).ceil().clamp(1, 1024),
                              height: (constraints.maxHeight * dpr).ceil().clamp(1, 1024),
                              policy: ResizeImagePolicy.fit,
                              allowUpscaling: false,
                            ),
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => placeholder(),
                            frameBuilder: (context, child, frame, synchronous) {
                              if (frame == null && !synchronous) return placeholder();
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () =>
                                    Navigator.of(context).push(ImageViewerPage.route(title: name, image: provider)),
                                child: child,
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
