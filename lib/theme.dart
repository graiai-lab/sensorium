import 'package:flutter/material.dart';

/// Semantic colors the Material 3 [ColorScheme] does not provide, in
/// light and dark variants so every widget renders correctly in both
/// modes. Access via `Theme.of(context).sensorium`.
///
/// Roles:
/// - warning*: advisory UI (demo banners, number-review banner, MDM
///   disclaimer, model-not-installed states). M3 has no warning role.
/// - success*: positive/ready states (Rec start button, model installed).
/// - mdm*: the MDM billing-level ramp (straightforward → high).
/// - transcriptTurnA/B: alternating VAD-segment colors (turn-taking
///   display without claiming speaker identity).
@immutable
class SensoriumColors extends ThemeExtension<SensoriumColors> {
  const SensoriumColors({
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.success,
    required this.onSuccess,
    required this.mdmStraightforward,
    required this.mdmLow,
    required this.mdmModerate,
    required this.mdmHigh,
    required this.transcriptTurnA,
    required this.transcriptTurnB,
  });

  /// Emphasis color for warning icons, borders, and badges.
  final Color warning;

  /// Background for warning banners.
  final Color warningContainer;

  /// Text/icons on [warningContainer].
  final Color onWarningContainer;

  /// Positive/ready emphasis (e.g. the Rec start button background).
  final Color success;

  /// Text/icons on [success].
  final Color onSuccess;

  /// MDM level ramp.
  final Color mdmStraightforward;
  final Color mdmLow;
  final Color mdmModerate;
  final Color mdmHigh;

  /// Alternating transcript turn colors.
  final Color transcriptTurnA;
  final Color transcriptTurnB;

  static const light = SensoriumColors(
    warning: Color(0xFF9A6C00),
    warningContainer: Color(0xFFFFECB3),
    onWarningContainer: Color(0xFF4E3A00),
    success: Color(0xFF2E7D32),
    onSuccess: Color(0xFFFFFFFF),
    mdmStraightforward: Color(0xFF616161),
    mdmLow: Color(0xFF1565C0),
    mdmModerate: Color(0xFFE65100),
    mdmHigh: Color(0xFFB3261E),
    transcriptTurnA: Color(0xFF1565C0),
    transcriptTurnB: Color(0xFF2E7D32),
  );

  static const dark = SensoriumColors(
    warning: Color(0xFFEEC148),
    warningContainer: Color(0xFF4E3A00),
    onWarningContainer: Color(0xFFFFDF9E),
    success: Color(0xFF7FD98A),
    onSuccess: Color(0xFF00390F),
    mdmStraightforward: Color(0xFFBDBDBD),
    mdmLow: Color(0xFF90CAF9),
    mdmModerate: Color(0xFFFFB74D),
    mdmHigh: Color(0xFFFFB4AB),
    transcriptTurnA: Color(0xFF90CAF9),
    transcriptTurnB: Color(0xFFA5D6A7),
  );

  @override
  SensoriumColors copyWith({
    Color? warning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? success,
    Color? onSuccess,
    Color? mdmStraightforward,
    Color? mdmLow,
    Color? mdmModerate,
    Color? mdmHigh,
    Color? transcriptTurnA,
    Color? transcriptTurnB,
  }) {
    return SensoriumColors(
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      onWarningContainer: onWarningContainer ?? this.onWarningContainer,
      success: success ?? this.success,
      onSuccess: onSuccess ?? this.onSuccess,
      mdmStraightforward: mdmStraightforward ?? this.mdmStraightforward,
      mdmLow: mdmLow ?? this.mdmLow,
      mdmModerate: mdmModerate ?? this.mdmModerate,
      mdmHigh: mdmHigh ?? this.mdmHigh,
      transcriptTurnA: transcriptTurnA ?? this.transcriptTurnA,
      transcriptTurnB: transcriptTurnB ?? this.transcriptTurnB,
    );
  }

  @override
  SensoriumColors lerp(SensoriumColors? other, double t) {
    if (other == null) return this;
    return SensoriumColors(
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      mdmStraightforward: Color.lerp(
        mdmStraightforward,
        other.mdmStraightforward,
        t,
      )!,
      mdmLow: Color.lerp(mdmLow, other.mdmLow, t)!,
      mdmModerate: Color.lerp(mdmModerate, other.mdmModerate, t)!,
      mdmHigh: Color.lerp(mdmHigh, other.mdmHigh, t)!,
      transcriptTurnA: Color.lerp(transcriptTurnA, other.transcriptTurnA, t)!,
      transcriptTurnB: Color.lerp(transcriptTurnB, other.transcriptTurnB, t)!,
    );
  }
}

/// Terse accessor: `Theme.of(context).sensorium.warning`.
extension SensoriumThemeX on ThemeData {
  /// The app's semantic color extension.
  ///
  /// Falls back to the brightness-matched palette when the extension is
  /// absent (e.g. widget tests pumping a bare ThemeData) — the fallback is
  /// exactly what [sensoriumTheme] would have installed, so behavior is
  /// identical either way.
  SensoriumColors get sensorium =>
      extension<SensoriumColors>() ??
      (brightness == Brightness.dark
          ? SensoriumColors.dark
          : SensoriumColors.light);
}

/// Builds the app theme for [brightness].
///
/// One source of truth: a teal-seeded M3 [ColorScheme] plus the
/// [SensoriumColors] extension. Cards sit on surfaceContainerHigh so they
/// separate from the background in dark mode (the pre-theme app rendered
/// as undifferentiated charcoal).
ThemeData sensoriumTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: Colors.teal,
    brightness: brightness,
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerHigh,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surfaceContainer,
    ),
    extensions: [
      if (brightness == Brightness.light)
        SensoriumColors.light
      else
        SensoriumColors.dark,
    ],
  );
}
