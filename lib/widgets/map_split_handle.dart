import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Tap divider between the Community map and its list panel.
///
/// The compact grip keeps the original visual language, while a Material
/// ripple and button semantics make the resize action discoverable on touch,
/// mouse and keyboard without requiring a precision drag gesture.
class MapSplitHandle extends StatelessWidget {
  const MapSplitHandle({
    super.key,
    required this.vertical,
    required this.onTap,
    required this.tooltip,
  });

  /// Thickness of the handle along the axis that separates the panes.
  static const double extent = 18;

  /// Length of the visible grip along the divider.
  static const double gripLength = 84;

  /// True for the vertical divider beside a side panel.
  final bool vertical;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final grip = Container(
      width: vertical ? 4 : gripLength,
      height: vertical ? gripLength : 4,
      decoration: BoxDecoration(
        color: scheme.outline.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(TabangRadius.pill),
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: scheme.surfaceContainerLow,
          child: InkWell(
            onTap: onTap,
            child: Semantics(
              button: true,
              label: tooltip,
              child: SizedBox(
                width: vertical ? extent : double.infinity,
                height: vertical ? double.infinity : extent,
                child: Center(child: grip),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
