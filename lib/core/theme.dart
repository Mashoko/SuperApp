import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_colors.dart';

export 'app_colors.dart';

class WunzaColors {
  // --- Glide brand (Super App) ---
  static const Color glidePrimary = Color(0xFF4A148C); // Deep Purple
  static const Color glideAccent = Color(0xFFFF6D00); // Vibrant Orange
  static const Color glideNeutral = Color(0xFFF5F5F7); // Light Gray

  // --- Existing Colors (Preserved for compatibility) ---
  static const Color primary = Color(0xFF00897B); // Original Teal
  static const Color secondary = Color(0xFF3E3E3E); // Dark Grey
  static const Color background = Color(0xFFF5F5F5); // Light Grey
  static const Color surface = Colors.white;
  static const Color error = Color(0xFFD32F2F);
  static const Color textPrimary = Color(0xFF212121);
  static const Color textSecondary = Color(0xFF757575);
  static const Color divider = Color(0xFFBDBDBD);
  static const Color success = Color(0xFF388E3C);

  // --- Premium Grey Palette ---
  static const Color premiumGrey = Color(0xFFF5F5F7);
  static const Color premiumSurface = Color(0xFFFFFFFF);
  static const Color premiumText = Color(0xFF1D1D1F);

  // --- NEW: Modern Palette (Added) ---
  static const Color indigo = Color(0xFF4F46E5);
  static const Color blueAccent = Color(0xFF3B82F6);
  static const Color orangeAccent = Color(0xFFF59E0B);
  static const Color greenAccent = Color(0xFF10B981);
  
  static const LinearGradient primaryGradient = LinearGradient(
    colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // --- Glass bottom nav tokens (nav-scoped only; phase 2 folds these
  // into the app-wide ColorScheme) ---
  static const Color navBgDark = Color(0xFF0B0B0E);
  static const Color navBgLight = Color(0xFFF2F1EE);
  static const Color navGlassDark = Color(0x801E1E24); // rgba(30,30,36,0.5)
  static const Color navGlassLight = Color(0x8CFFFFFF); // rgba(255,255,255,0.55)
  static const Color navIndicator = Color(0xFF9B8CFF); // violet, active-tab glow only
  static const Color padGradientStart = Color(0xFFFF7A45); // coral
  static const Color padGradientEnd = Color(0xFFFF4D6D); // pink

  // --- Dark dialer redesign tokens (dialer + contacts dark variant only) ---
  static const LinearGradient dialerBackgroundGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF2A1F4D), Color(0xFF0B0A17)],
  );
  static const Color dialerPanelFill = Color(0x0AFFFFFF); // rgba(255,255,255,0.04)
  static const Color dialerKeypadFill = Color(0x14FFFFFF); // rgba(255,255,255,0.08)
  static const Color dialerNavActive = Color(0xFF4DD8E0); // cyan/teal
  static const LinearGradient dialerCallGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [indigo, blueAccent],
  );
}

class WunzaTheme {
  static ThemeData get darkTheme {
    const c = AppColors.dark;
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFFC08CFA),
      onPrimary: Color(0xFF1A0033),
      primaryContainer: Color(0xFF7200C8),
      onPrimaryContainer: Colors.white,
      secondary: Color(0xFFFF8500),
      onSecondary: Color(0xFF1A0B00),
      secondaryContainer: Color(0xFF3A2410),
      onSecondaryContainer: Color(0xFFFFD6A8),
      tertiary: Color(0xFFA855F7),
      onTertiary: Colors.white,
      error: Color(0xFFEF4444),
      onError: Colors.white,
      errorContainer: Color(0xFF3B1214),
      onErrorContainer: Color(0xFFFCA5A5),
      surface: Color(0xFF171326),
      onSurface: Colors.white,
      onSurfaceVariant: Color(0xFFB7AEC7),
      surfaceContainerLowest: Color(0xFF090812),
      surfaceContainerLow: Color(0xFF100D1C),
      surfaceContainer: Color(0xFF171326),
      surfaceContainerHigh: Color(0xFF201833),
      surfaceContainerHighest: Color(0xFF281F3D),
      outline: Color(0xFF4A3A63),
      outlineVariant: Color(0xFF302342),
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: Color(0xFFEDE7F6),
      onInverseSurface: Color(0xFF1D1233),
      inversePrimary: Color(0xFF4B1587),
      surfaceTint: Colors.transparent,
    );
    final rounded12 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    OutlineInputBorder inputBorder(Color color, [double width = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: color, width: width),
        );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      extensions: const [c],
      scaffoldBackgroundColor: c.page,
      canvasColor: c.page,
      cardColor: c.card,
      dividerColor: c.border,
      dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        systemOverlayStyle: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: c.page,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
        titleTextStyle: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w600, color: c.text),
      ),
      cardTheme: CardThemeData(
        color: c.card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: c.border),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: c.textSecondary,
        textColor: c.text,
        tileColor: Colors.transparent,
      ),
      iconTheme: IconThemeData(color: c.textSecondary),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: c.brandFill,
          foregroundColor: c.onBrandFill,
          disabledBackgroundColor: c.surface,
          disabledForegroundColor: c.textMuted,
          shape: rounded12,
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
          elevation: 0,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.brandFill,
          foregroundColor: c.onBrandFill,
          shape: rounded12,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.brand,
          backgroundColor: c.surface,
          side: BorderSide(color: c.border),
          shape: rounded12,
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: c.brand),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: c.brandFill,
        foregroundColor: c.onBrandFill,
        elevation: 4,
        shape: const CircleBorder(),
      ),
      textTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme).copyWith(
        displayLarge: GoogleFonts.inter(fontSize: 32, fontWeight: FontWeight.bold, color: c.text),
        displayMedium: GoogleFonts.inter(fontSize: 28, fontWeight: FontWeight.bold, color: c.text),
        displaySmall: GoogleFonts.inter(fontSize: 24, fontWeight: FontWeight.bold, color: c.text),
        headlineLarge: GoogleFonts.inter(fontSize: 22, fontWeight: FontWeight.bold, color: c.text),
        headlineMedium: GoogleFonts.inter(fontSize: 20, fontWeight: FontWeight.bold, color: c.text),
        headlineSmall: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.bold, color: c.text),
        titleLarge: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.bold, color: c.text),
        titleMedium: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w500, color: c.text),
        titleSmall: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500, color: c.text),
        bodyLarge: GoogleFonts.inter(fontSize: 16, color: c.text),
        bodyMedium: GoogleFonts.inter(fontSize: 14, color: c.textSecondary),
        bodySmall: GoogleFonts.inter(fontSize: 12, color: c.textSecondary),
        labelLarge: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600, color: c.text),
        labelMedium: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w500, color: c.textSecondary),
        labelSmall: GoogleFonts.inter(fontSize: 11, fontWeight: FontWeight.w500, color: c.textMuted),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface,
        border: inputBorder(c.border),
        enabledBorder: inputBorder(c.border),
        focusedBorder: inputBorder(const Color(0xFFA855F7), 2),
        errorBorder: inputBorder(c.error),
        focusedErrorBorder: inputBorder(c.error, 2),
        disabledBorder: inputBorder(c.border.withValues(alpha: 0.5)),
        labelStyle: TextStyle(color: c.textSecondary),
        floatingLabelStyle: const TextStyle(color: Color(0xFFC08CFA)),
        hintStyle: TextStyle(color: c.textMuted),
        helperStyle: TextStyle(color: c.textMuted),
        errorStyle: TextStyle(color: c.error),
        prefixIconColor: c.textSecondary,
        suffixIconColor: c.textSecondary,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: const Color(0xFFC08CFA),
        selectionColor: const Color(0xFF7200C8).withValues(alpha: 0.5),
        selectionHandleColor: const Color(0xFFC08CFA),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: c.border),
        ),
        titleTextStyle: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w600, color: c.text),
        contentTextStyle: GoogleFonts.inter(fontSize: 15, color: c.textSecondary),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        modalBackgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: false,
        dragHandleColor: c.border,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.card,
        contentTextStyle: GoogleFonts.inter(fontSize: 14, color: c.text),
        actionTextColor: c.cta,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.card,
        surfaceTintColor: Colors.transparent,
        textStyle: GoogleFonts.inter(fontSize: 14, color: c.text),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(c.card),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(backgroundColor: WidgetStatePropertyAll(c.card)),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        headerBackgroundColor: c.card,
        headerForegroundColor: c.text,
      ),
      timePickerTheme: TimePickerThemeData(backgroundColor: c.surface),
      chipTheme: ChipThemeData(
        backgroundColor: c.surface,
        selectedColor: c.brandSoft,
        side: BorderSide(color: c.border),
        labelStyle: GoogleFonts.inter(fontSize: 13, color: c.text),
        secondaryLabelStyle: GoogleFonts.inter(fontSize: 13, color: c.text),
        checkmarkColor: c.brand,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: c.text,
        unselectedLabelColor: c.textMuted,
        indicatorColor: const Color(0xFFA855F7),
        dividerColor: c.border,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: c.navBar,
        surfaceTintColor: Colors.transparent,
        indicatorColor: c.brandSoft,
        iconTheme: WidgetStateProperty.resolveWith((s) =>
            IconThemeData(color: s.contains(WidgetState.selected) ? c.navActive : c.textMuted)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => GoogleFonts.inter(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: s.contains(WidgetState.selected) ? c.text : c.textMuted)),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: c.navBar,
        selectedItemColor: c.navActive,
        unselectedItemColor: c.textMuted,
      ),
      bottomAppBarTheme: BottomAppBarThemeData(color: c.navBar, elevation: 0),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: Color(0xFFA855F7),
        linearTrackColor: Color(0xFF302342),
        circularTrackColor: Colors.transparent,
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? c.brandFill : Colors.transparent),
        checkColor: const WidgetStatePropertyAll(Colors.white),
        side: BorderSide(color: c.textMuted, width: 1.5),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? const Color(0xFFC08CFA) : c.textMuted),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : c.textMuted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.brandFill : c.surface,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.brandFill : c.border,
        ),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        iconColor: c.textSecondary,
        collapsedIconColor: c.textMuted,
        textColor: c.text,
        collapsedTextColor: c.text,
      ),
    );
  }

  static ThemeData get lightTheme {
    return ThemeData(
      useMaterial3: true,
      extensions: const [AppColors.light],

      // Glide: Deep Purple primary, Vibrant Orange secondary/accent
        colorScheme: ColorScheme.fromSeed(
          seedColor: WunzaColors.glidePrimary,
          primary: WunzaColors.glidePrimary,
          secondary: WunzaColors.glideAccent,
          surface: WunzaColors.surface,
          error: WunzaColors.error,
        ),
      
      scaffoldBackgroundColor: WunzaColors.glideNeutral,
      
      // 2. Modern Transparent App Bar
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: WunzaColors.textPrimary,
        elevation: 0,
        centerTitle: true,
      ),

      // 3. Preserved Button Styling (Critical for forms)
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: WunzaColors.glidePrimary,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), // Slightly more rounded
          ),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: WunzaColors.glidePrimary,
          side: const BorderSide(color: WunzaColors.glidePrimary),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),

      // Section headers: bold; card titles: medium; subtitles: lighter gray
      textTheme: GoogleFonts.interTextTheme().copyWith(
        displayLarge: GoogleFonts.inter(
          fontSize: 32,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        displayMedium: GoogleFonts.inter(
          fontSize: 28,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        displaySmall: GoogleFonts.inter(
          fontSize: 24,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        headlineLarge: GoogleFonts.inter(
          fontSize: 22,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        headlineMedium: GoogleFonts.inter(
          fontSize: 20,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        headlineSmall: GoogleFonts.inter(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        titleLarge: GoogleFonts.inter(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: WunzaColors.textPrimary,
        ),
        titleMedium: GoogleFonts.inter(
          fontSize: 16,
          fontWeight: FontWeight.w500,
          color: WunzaColors.textPrimary,
        ),
        titleSmall: GoogleFonts.inter(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: WunzaColors.textPrimary,
        ),
        bodyLarge: GoogleFonts.inter(
          fontSize: 16,
          color: WunzaColors.textPrimary,
        ),
        bodyMedium: GoogleFonts.inter(
          fontSize: 14,
          color: WunzaColors.textPrimary,
        ),
        bodySmall: GoogleFonts.inter(
          fontSize: 12,
          color: WunzaColors.textSecondary,
        ),
        labelMedium: GoogleFonts.inter(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: WunzaColors.textSecondary,
        ),
      ),

      // 5. Preserved Input Decoration (Critical for Login/Signup)
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: WunzaColors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12), // Updated radius
          borderSide: const BorderSide(color: WunzaColors.divider),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: WunzaColors.divider),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: WunzaColors.glidePrimary, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    );
  }
}