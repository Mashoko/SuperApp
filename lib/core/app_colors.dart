import 'package:flutter/material.dart';

/// The app's colour tokens, one set for light and one for dark. Widgets read
/// them with `context.colors` instead of hard-coding colours, so every screen
/// follows the theme the user picked (or the phone's setting).
///
/// Dark follows the "premium dark" palette: near-black background, layered
/// purple-tinted surfaces, one flat purple brand colour and orange for the
/// main action. No gradients or glows: depth comes from surface steps and
/// hairline borders.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.page,
    required this.pageAccent,
    required this.surface,
    required this.card,
    required this.border,
    required this.text,
    required this.textSecondary,
    required this.textMuted,
    required this.brand,
    required this.brandFill,
    required this.onBrandFill,
    required this.brandSoft,
    required this.cta,
    required this.onCta,
    required this.success,
    required this.warning,
    required this.warningSurface,
    required this.warningBorder,
    required this.error,
    required this.walletCard,
    required this.navBar,
    required this.navBorder,
    required this.navActive,
    required this.shadow,
    required this.inset,
    required this.selectedFill,
    required this.onSelectedFill,
    required this.accent,
    required this.accentFill,
  });

  /// Screen background.
  final Color page;

  /// The large soft circle behind the top of the home screen.
  final Color pageAccent;

  /// Buttons, inputs and tiles that sit on the page.
  final Color surface;

  /// Cards one step above [surface].
  final Color card;

  /// Hairline borders around surfaces and cards.
  final Color border;

  final Color text;
  final Color textSecondary;
  final Color textMuted;

  /// Purple for icons, links and text on the page (readable on [page]).
  final Color brand;

  /// Solid purple behind white text or icons (chat button, selected chips).
  final Color brandFill;
  final Color onBrandFill;

  /// Tinted purple for pills and icon containers.
  final Color brandSoft;

  /// The one main action colour (Top Up, primary buttons).
  final Color cta;
  final Color onCta;

  final Color success;
  final Color warning;

  /// Amber/brown surface for warnings such as the KYC banner and "Soon" badges.
  final Color warningSurface;
  final Color warningBorder;
  final Color error;

  /// Flat fill of the SIM wallet card in dark mode (light keeps its own look).
  final Color walletCard;

  final Color navBar;
  final Color navBorder;
  final Color navActive;

  /// Drop shadow for things that float (nav bar, chat button).
  final Color shadow;

  /// Recessed fill inside a card: image placeholders, quantity steppers.
  final Color inset;

  /// Strong fill for a selected chip or a compact action ("Add").
  final Color selectedFill;
  final Color onSelectedFill;

  /// The older teal accent (shop icons, prices, buttons). Teal in light mode,
  /// brand purple in dark so it matches the rest of the dark theme.
  final Color accent;

  /// [accent] as a button or badge fill, with white text on it.
  final Color accentFill;

  static const light = AppColors(
    page: Color(0xFFF5F4F8),
    pageAccent: Color(0xFFE8E2F4),
    surface: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    border: Color(0xFFD9CDF0),
    text: Color(0xFF1D1233),
    textSecondary: Color(0xFF757575),
    textMuted: Color(0xFF757575),
    brand: Color(0xFF4B1587),
    brandFill: Color(0xFF4A148C),
    onBrandFill: Color(0xFFFFFFFF),
    brandSoft: Color(0xFFE2DAF1),
    cta: Color(0xFFFF7A1A),
    onCta: Color(0xFF2A0A52),
    success: Color(0xFF2E7D32),
    warning: Color(0xFFB45309),
    warningSurface: Color(0xFFFFF7E6),
    warningBorder: Color(0xFFF5D58A),
    error: Color(0xFFD32F2F),
    walletCard: Color(0xFF4B1587),
    navBar: Color(0xFFFFFFFF),
    navBorder: Color(0xFFE5E0EE),
    navActive: Color(0xFF4B1587),
    shadow: Color(0x24000000),
    inset: Color(0xFFF5F5F7),
    selectedFill: Color(0xFF1D1D1F),
    onSelectedFill: Color(0xFFFFFFFF),
    accent: Color(0xFF00897B),
    accentFill: Color(0xFF00897B),
  );

  static const dark = AppColors(
    page: Color(0xFF090812),
    pageAccent: Color(0xFF130F22),
    surface: Color(0xFF171326),
    card: Color(0xFF201833),
    border: Color(0xFF302342),
    text: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFB7AEC7),
    textMuted: Color(0xFF81768F),
    brand: Color(0xFFC08CFA),
    brandFill: Color(0xFF7200C8),
    onBrandFill: Color(0xFFFFFFFF),
    brandSoft: Color(0xFF2A1A45),
    cta: Color(0xFFFF8500),
    onCta: Color(0xFF1A0B00),
    success: Color(0xFF22C55E),
    warning: Color(0xFFFBBF24),
    warningSurface: Color(0xFF2A1F0E),
    warningBorder: Color(0xFF5C4317),
    error: Color(0xFFEF4444),
    walletCard: Color(0xFF3D0A73),
    navBar: Color(0xFF15111F),
    navBorder: Color(0xFF302342),
    navActive: Color(0xFFC08CFA),
    shadow: Color(0x80000000),
    inset: Color(0xFF171326),
    selectedFill: Color(0xFF7200C8),
    onSelectedFill: Color(0xFFFFFFFF),
    accent: Color(0xFFC08CFA),
    accentFill: Color(0xFF7200C8),
  );

  @override
  AppColors copyWith({
    Color? page,
    Color? pageAccent,
    Color? surface,
    Color? card,
    Color? border,
    Color? text,
    Color? textSecondary,
    Color? textMuted,
    Color? brand,
    Color? brandFill,
    Color? onBrandFill,
    Color? brandSoft,
    Color? cta,
    Color? onCta,
    Color? success,
    Color? warning,
    Color? warningSurface,
    Color? warningBorder,
    Color? error,
    Color? walletCard,
    Color? navBar,
    Color? navBorder,
    Color? navActive,
    Color? shadow,
    Color? inset,
    Color? selectedFill,
    Color? onSelectedFill,
    Color? accent,
    Color? accentFill,
  }) =>
      AppColors(
        page: page ?? this.page,
        pageAccent: pageAccent ?? this.pageAccent,
        surface: surface ?? this.surface,
        card: card ?? this.card,
        border: border ?? this.border,
        text: text ?? this.text,
        textSecondary: textSecondary ?? this.textSecondary,
        textMuted: textMuted ?? this.textMuted,
        brand: brand ?? this.brand,
        brandFill: brandFill ?? this.brandFill,
        onBrandFill: onBrandFill ?? this.onBrandFill,
        brandSoft: brandSoft ?? this.brandSoft,
        cta: cta ?? this.cta,
        onCta: onCta ?? this.onCta,
        success: success ?? this.success,
        warning: warning ?? this.warning,
        warningSurface: warningSurface ?? this.warningSurface,
        warningBorder: warningBorder ?? this.warningBorder,
        error: error ?? this.error,
        walletCard: walletCard ?? this.walletCard,
        navBar: navBar ?? this.navBar,
        navBorder: navBorder ?? this.navBorder,
        navActive: navActive ?? this.navActive,
        shadow: shadow ?? this.shadow,
        inset: inset ?? this.inset,
        selectedFill: selectedFill ?? this.selectedFill,
        onSelectedFill: onSelectedFill ?? this.onSelectedFill,
        accent: accent ?? this.accent,
        accentFill: accentFill ?? this.accentFill,
      );

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      page: l(page, other.page),
      pageAccent: l(pageAccent, other.pageAccent),
      surface: l(surface, other.surface),
      card: l(card, other.card),
      border: l(border, other.border),
      text: l(text, other.text),
      textSecondary: l(textSecondary, other.textSecondary),
      textMuted: l(textMuted, other.textMuted),
      brand: l(brand, other.brand),
      brandFill: l(brandFill, other.brandFill),
      onBrandFill: l(onBrandFill, other.onBrandFill),
      brandSoft: l(brandSoft, other.brandSoft),
      cta: l(cta, other.cta),
      onCta: l(onCta, other.onCta),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      warningSurface: l(warningSurface, other.warningSurface),
      warningBorder: l(warningBorder, other.warningBorder),
      error: l(error, other.error),
      walletCard: l(walletCard, other.walletCard),
      navBar: l(navBar, other.navBar),
      navBorder: l(navBorder, other.navBorder),
      navActive: l(navActive, other.navActive),
      shadow: l(shadow, other.shadow),
      inset: l(inset, other.inset),
      selectedFill: l(selectedFill, other.selectedFill),
      onSelectedFill: l(onSelectedFill, other.onSelectedFill),
      accent: l(accent, other.accent),
      accentFill: l(accentFill, other.accentFill),
    );
  }
}

extension ThemedAccent on Color {
  /// A service or category colour made readable for the current theme: in
  /// dark mode dark tones (brown, deep purple, dark blue) are lifted so the
  /// icon still stands out on the dark surface. Light mode is unchanged.
  Color on(BuildContext context) {
    if (Theme.of(context).brightness != Brightness.dark) return this;
    final hsl = HSLColor.fromColor(this);
    return hsl.lightness >= 0.66 ? this : hsl.withLightness(0.68).withSaturation((hsl.saturation * 0.9).clamp(0, 1)).toColor();
  }
}

extension AppColorsContext on BuildContext {
  /// The colour tokens for the current theme. Falls back to the light set if a
  /// theme without the extension is in use (tests, isolated widgets).
  AppColors get colors => Theme.of(this).extension<AppColors>() ?? AppColors.light;

  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  /// Keeps a screen's existing light colour and uses [dark] in dark mode.
  Color lightOr(Color light, Color dark) => isDark ? dark : light;
}
