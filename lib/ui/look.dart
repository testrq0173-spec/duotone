import 'package:flutter/material.dart';

import '../data/preset.dart';

/// The look of the theme picked (`preset.dart`), as ytm-rs's `theme.rs` draws it: white or
/// black glass over what's behind the app.
class Glass extends ThemeExtension<Glass> {
  const Glass({
    required this.light,
    required this.base,
    required this.dim,
    required this.faint,
    required this.menu,
    required this.sheet,
    required this.preset,
  });

  final bool light;

  /// Under the album art, and where there's none.
  final Color base;
  final Color dim;
  final Color faint;
  final Color menu;

  /// Settings, which nothing shows through.
  final Color sheet;
  final Preset preset;

  double get card => preset.card;
  double get thumb => preset.thumb;
  double get panelRadius => preset.panel;

  static Glass of(BuildContext context) => Theme.of(context).extension<Glass>()!;

  /// White at [a], or black in light mode: panels, chips, hovered rows.
  Color glass(double a) => (light ? Colors.black : Colors.white).withValues(alpha: a);

  /// A bar over the page: darker than it, or lighter in light mode.
  Color panel(double a) => (light ? Colors.white : Colors.black).withValues(alpha: a);

  /// A button of glass, beside a solid one.
  ButtonStyle get button => FilledButton.styleFrom(
    backgroundColor: glass(preset.buttonFill + 0.02),
    foregroundColor: light ? const Color(0xFF16141A) : preset.text ?? const Color(0xFFF2F0F5),
    side: preset.buttonEdge > 0 ? BorderSide(color: glass(preset.buttonEdge)) : null,
  );

  Color get searchFill {
    final own = light ? null : preset.searchColor;
    // A field that can't be told from the page would only be a word on it.
    return own?.withValues(alpha: preset.searchAlpha.clamp(0.3, 1)) ?? glass(preset.searchAlpha.clamp(0.05, 0.2));
  }

  OutlinedBorder get searchShape => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(preset.searchRadius),
    side: preset.searchEdge > 0 ? BorderSide(color: glass(preset.searchEdge)) : BorderSide.none,
  );

  /// Heavier in themes that have everything bold.
  FontWeight weight(FontWeight w) => preset.allBold && w.value < 700 ? FontWeight.w700 : w;

  @override
  Glass copyWith() => this;
  @override
  Glass lerp(Glass? other, double t) => t < 0.5 || other == null ? this : other;
}

ThemeData duotoneTheme(Preset preset, Color accent, {required bool light, bool accentControls = false}) {
  final glass = light
      ? Glass(
          light: true,
          base: preset.solidLight ?? const Color(0xFFF6F4F8),
          dim: const Color(0xFF56525E),
          faint: const Color(0xFF7C7684),
          menu: const Color(0xFFFCFBFD),
          sheet: const Color(0xFFF1EFF4),
          preset: preset,
        )
      : Glass(
          light: false,
          base: preset.solid,
          dim: preset.dim,
          faint: Color.lerp(preset.dim, preset.solid, 0.3)!,
          menu: preset.menu,
          sheet: preset.sheet,
          preset: preset,
        );
  final font = preset.font;
  final panelRadius = preset.panel;
  final text = light ? const Color(0xFF16141A) : preset.text ?? const Color(0xFFF2F0F5);
  final edge = preset.menuEdge > 0 ? BorderSide(color: glass.glass(preset.menuEdge)) : BorderSide.none;
  final heading = preset.headingWeight;
  final headingSize = 21 * preset.headingSize / 24;
  // On light, an accent made for dark would be hard to read.
  final shown = light ? Color.lerp(accent, Colors.black, 0.35)! : accent;
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: light ? Brightness.light : Brightness.dark)
      .copyWith(
        primary: shown,
        onPrimary: shown.computeLuminance() > 0.4 ? const Color(0xFF16141A) : Colors.white,
        surface: glass.base,
        surfaceContainer: glass.menu,
        surfaceContainerHigh: glass.menu,
        surfaceContainerHighest: glass.glass(0.12),
        surfaceTint: Colors.transparent,
        onSurface: text,
        onSurfaceVariant: glass.dim,
        outline: glass.glass(0.25),
        outlineVariant: glass.glass(0.08),
      );
  // Inter needs none of the extra spacing Material gives Roboto.
  const flat = TextStyle(letterSpacing: 0);
  const plain = TextTheme(
    headlineMedium: flat,
    headlineSmall: flat,
    titleLarge: flat,
    titleMedium: flat,
    titleSmall: flat,
    bodyLarge: flat,
    bodyMedium: flat,
    bodySmall: flat,
    labelLarge: flat,
    labelMedium: flat,
    labelSmall: flat,
  );
  final base = ThemeData(colorScheme: scheme, fontFamily: font, textTheme: plain, extensions: [glass]);
  final t = base.textTheme;
  // The main button is the text's color with the page's on it: white on dark.
  final solid = FilledButton.styleFrom(
    backgroundColor: accentControls ? shown : text,
    foregroundColor: accentControls ? scheme.onPrimary : glass.base,
    textStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 14),
  );
  return base.copyWith(
    // The album art shows through every page.
    scaffoldBackgroundColor: Colors.transparent,
    splashFactory: InkSparkle.splashFactory,
    textTheme: t.copyWith(
      headlineMedium: t.headlineMedium?.copyWith(fontWeight: preset.listTitleWeight, fontSize: 28, letterSpacing: -0.4),
      headlineSmall: t.headlineSmall?.copyWith(fontWeight: preset.listTitleWeight, fontSize: 24, letterSpacing: -0.3),
      titleLarge: t.titleLarge?.copyWith(
        fontWeight: heading,
        fontSize: headingSize,
        letterSpacing: headingSize * preset.headingSpacing,
      ),
      titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 16),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      scrolledUnderElevation: 0,
      titleTextStyle: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, fontSize: 21, color: text),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: _FadeThrough(), TargetPlatform.windows: _FadeThrough()},
    ),
    listTileTheme: ListTileThemeData(
      iconColor: glass.dim,
      titleTextStyle: t.bodyLarge?.copyWith(fontSize: 15, fontWeight: glass.weight(FontWeight.w600), color: text),
      minTileHeight: (preset.menuRow + 14).clamp(46, 56),
      subtitleTextStyle: t.bodyMedium?.copyWith(fontSize: 13, color: glass.dim),
    ),
    iconTheme: IconThemeData(color: text, size: 22),
    dividerTheme: DividerThemeData(color: glass.glass(0.08), space: 1, thickness: 1),
    filledButtonTheme: FilledButtonThemeData(style: solid),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? text : Colors.transparent,
        ),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? glass.base : text),
        side: WidgetStatePropertyAll(BorderSide(color: glass.glass(0.15))),
      ),
    ),
    chipTheme: ChipThemeData(
      color: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? text : glass.glass(0.12)),
      elevation: 0,
      pressElevation: 0,
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(preset.chip)),
      showCheckmark: false,
      labelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 13.5, color: text),
      secondaryLabelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 13.5, color: glass.base),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      labelColor: text,
      unselectedLabelColor: glass.dim,
      indicatorColor: shown,
      labelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 14.5),
      unselectedLabelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w500, fontSize: 14.5),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: glass.menu,
      showDragHandle: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(preset.menuRadius + 4)),
        side: edge,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: glass.menu,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(panelRadius), side: edge),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: glass.menu,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(preset.menuRadius), side: edge),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: light ? glass.menu : preset.toast ?? glass.menu,
      contentTextStyle: TextStyle(
        fontFamily: font,
        // Some themes' messages are white, with dark text on them.
        color: !light && (preset.toast?.computeLuminance() ?? 0) > 0.5
            ? preset.toastText ?? const Color(0xFF16141A)
            : text,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(preset.toastRadius)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? shown : glass.glass(0.16)),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: accentControls ? shown : text,
      inactiveTrackColor: glass.glass(0.2),
      secondaryActiveTrackColor: glass.glass(0.2),
      thumbColor: text,
      trackHeight: 4,
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    ),
  );
}

/// One page fades out before the next fades in: pages are see-through, so sliding one
/// over another would show both.
class _FadeThrough extends PageTransitionsBuilder {
  const _FadeThrough();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondary,
    Widget child,
  ) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: const Interval(0.4, 1)),
    child: FadeTransition(
      opacity: ReverseAnimation(CurvedAnimation(parent: secondary, curve: const Interval(0, 0.4))),
      child: child,
    ),
  );
}

/// Lucide's icons, by the codepoints ytm-rs uses.
abstract final class Lucide {
  static const _f = 'Lucide';
  static const house = IconData(0xe0f5, fontFamily: _f);
  static const compass = IconData(0xe09b, fontFamily: _f);
  static const library = IconData(0xe100, fontFamily: _f);
  static const search = IconData(0xe151, fontFamily: _f);
  static const chevronRight = IconData(0xe06f, fontFamily: _f);
  static const chevronUp = IconData(0xe070, fontFamily: _f);
  static const chevronDown = IconData(0xe06d, fontFamily: _f);
  static const skipBack = IconData(0xe15f, fontFamily: _f);
  static const skipForward = IconData(0xe160, fontFamily: _f);
  static const shuffle = IconData(0xe15e, fontFamily: _f);
  static const repeat = IconData(0xe146, fontFamily: _f);
  static const repeatOne = IconData(0xe1fd, fontFamily: _f);
  static const heart = IconData(0xe0f2, fontFamily: _f);
  static const listMusic = IconData(0xe2e0, fontFamily: _f);
  static const micVocal = IconData(0xe349, fontFamily: _f);
  static const x = IconData(0xe1b2, fontFamily: _f);
  static const history = IconData(0xe1f5, fontFamily: _f);
  static const trash = IconData(0xe18e, fontFamily: _f);
  static const ellipsis = IconData(0xe0b7, fontFamily: _f);
  static const listPlus = IconData(0xe23f, fontFamily: _f);
  static const listMinus = IconData(0xe23e, fontFamily: _f);
  static const radio = IconData(0xe142, fontFamily: _f);
  static const disc = IconData(0xe494, fontFamily: _f);
  static const user = IconData(0xe19f, fontFamily: _f);
  static const settings = IconData(0xe154, fontFamily: _f);
  static const music = IconData(0xe122, fontFamily: _f);
  static const check = IconData(0xe06c, fontFamily: _f);
  static const download = IconData(0xe0b2, fontFamily: _f);
  static const plus = IconData(0xe13d, fontFamily: _f);
  static const chevronLeft = IconData(0xe06e, fontFamily: _f);
  static const play = IconData(0xe13c, fontFamily: _f);
  static const pause = IconData(0xe12e, fontFamily: _f);
  static const cast = IconData(0xe06a, fontFamily: _f);
  static const listChecks = IconData(0xe1d0, fontFamily: _f);
  static const users = IconData(0xe1a4, fontFamily: _f);
  static const copy = IconData(0xe09e, fontFamily: _f);
  static const link = IconData(0xe102, fontFamily: _f);
  static const crown = IconData(0xe1d6, fontFamily: _f);
  static const headphones = IconData(0xe0f1, fontFamily: _f);
  static const pin = IconData(0xe259, fontFamily: _f);
}
