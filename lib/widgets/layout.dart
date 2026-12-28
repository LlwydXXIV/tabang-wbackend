import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Shared responsive breakpoints for the complete TABANG interface.
///
/// Breakpoints use logical pixels (the usable Flutter window size), not the
/// device's physical display resolution. This also makes the layout respond
/// correctly to rotation, foldables and desktop split-screen resizing.
class TabangBreakpoints {
  const TabangBreakpoints._();

  /// Compact phones and narrow windows: single-column content.
  static const double phone = 600;

  /// Expanded tablets and wide phones: balanced, selectively multi-column UI.
  static const double tablet = 1024;

  /// Desktop navigation and the existing desktop shell.
  static const double navigationRail = 1024;
}

/// The three layout families share the same components, colours and features.
/// Only sizing, spacing and arrangement change between modes.
enum TabangLayoutMode { compact, expanded, desktop }

extension TabangLayout on BuildContext {
  double get width => MediaQuery.sizeOf(this).width;
  double get height => MediaQuery.sizeOf(this).height;

  bool get isPhone => width < TabangBreakpoints.phone;

  bool get isTablet =>
      width >= TabangBreakpoints.phone && width < TabangBreakpoints.tablet;

  bool get isDesktop => width >= TabangBreakpoints.tablet;

  bool get isLandscape =>
      MediaQuery.orientationOf(this) == Orientation.landscape;

  TabangLayoutMode get layoutMode {
    if (isPhone) return TabangLayoutMode.compact;
    if (isTablet) return TabangLayoutMode.expanded;
    return TabangLayoutMode.desktop;
  }

  bool get isCompactLayout => layoutMode == TabangLayoutMode.compact;
  bool get isExpandedLayout => layoutMode == TabangLayoutMode.expanded;
  bool get isDesktopLayout => layoutMode == TabangLayoutMode.desktop;

  /// Content column count for pages that can safely use a grid.
  /// Individual pages should still use LayoutBuilder when nested in a panel.
  int get contentColumns => isPhone ? 1 : (isTablet ? 2 : 3);

  /// Consistent page gutters: compact on phones, balanced on tablets, and
  /// spacious on desktop without wasting the narrow content area.
  EdgeInsets get pagePadding => EdgeInsets.all(
    isPhone ? 12.0 : (isTablet ? 20.0 : TabangSpace.xl),
  );

  /// Standard gaps scale with the layout family without changing typography
  /// or the visual language of the app.
  double get sectionGap =>
      isPhone ? TabangSpace.md : (isTablet ? 20.0 : TabangSpace.xl);

  double get cardGap =>
      isPhone ? TabangSpace.sm : (isTablet ? TabangSpace.md : TabangSpace.lg);

  /// A content column that stops growing on very wide monitors.
  double get readableMaxWidth => 1200;

  /// Width available to a readable form/detail column on larger displays.
  double get readableContentWidth =>
      width < readableMaxWidth ? width : readableMaxWidth;
}
