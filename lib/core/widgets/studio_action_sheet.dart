import 'package:flutter/material.dart';

import '../theme/studio_tokens.dart';
import 'studio_motion.dart';

/// One row in a studio action sheet. `value` is returned by
/// [showStudioActions]; it only has to be unique within that sheet.
class StudioAction {
  const StudioAction({
    required this.value,
    required this.label,
    this.icon,
    this.enabled = true,
    this.destructive = false,
    this.primary = false,
  });

  final String value;
  final String label;
  final IconData? icon;
  final bool enabled;
  final bool destructive;
  final bool primary;
}

/// The one action-sheet used by every overflow menu in the app.
///
/// A fitted, scrollable sheet rather than a popup menu: the clip sheet alone
/// has more rows than a short screen shows, and a popup put Delete below the
/// fold. Callers compare the returned value against their own [StudioAction]s,
/// which is why a dismissed sheet answers `null` and never an empty string.
Future<String?> showStudioActions(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<StudioAction> actions,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: Colors.black54,
    builder: (sheetContext) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
        ),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            color: StudioColors.surface,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(StudioRadius.sheet),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const StudioSheetHandle(
                margin: EdgeInsets.only(top: 10, bottom: 2),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    StudioSpace.x4, 2, StudioSpace.x1, StudioSpace.x2),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: StudioColors.textPrimary,
                              letterSpacing: -0.2,
                            ),
                          ),
                          if (subtitle != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: StudioColors.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: StudioColors.hairline),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: StudioSpace.x1),
                  children: [
                    for (final action in actions)
                      _ActionRow(
                        action: action,
                        onTap: action.enabled
                            ? () => Navigator.pop(sheetContext, action.value)
                            : null,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.action, required this.onTap});

  final StudioAction action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tint = action.destructive
        ? StudioColors.error
        : action.primary
            ? StudioColors.control
            : StudioColors.textSecondary;
    return StudioPressable(
      semanticLabel: action.label,
      enabled: action.enabled,
      onTap: onTap,
      child: SizedBox(
        height: StudioSpace.touchTarget,
        child: Row(
          children: [
            const SizedBox(width: StudioSpace.x3),
            if (action.icon != null) ...[
              Icon(action.icon, size: 18, color: tint),
              const SizedBox(width: StudioSpace.x3),
            ],
            Expanded(
              child: Text(
                action.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: action.primary
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: !action.enabled
                      ? StudioColors.textTertiary
                      : action.destructive
                          ? StudioColors.error
                          : StudioColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: StudioSpace.x3),
          ],
        ),
      ),
    );
  }
}
