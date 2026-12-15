import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

import 'sim_wallet_data.dart';

/// Colours of the SIM wallet card (from the approved design).
abstract final class SimColors {
  static const page = Color(0xFFF5F4F8);
  static const pageCircle = Color(0xFFE8E2F4);
  static const ink = Color(0xFF1D1233);
  static const brand = Color(0xFF4B1587);
  static const pillBorder = Color(0xFFD9CDF0);
  static const avatarFill = Color(0xFFE2DAF1);
  static const gradStart = Color(0xFF6A28B8);
  static const gradEnd = Color(0xFF32095F);
  static const label = Color(0xFFE6D8F8);
  static const number = Color(0xFFF4DFA3);
  static const topUp = Color(0xFFFF7A1A);
  static const topUpText = Color(0xFF2A0A52);
  static const focus = Color(0xFFFFD9B8);
}

/// Plus Jakarta Sans is bundled as a variable font, so the weight axis is set
/// explicitly as well as [FontWeight].
TextStyle jakarta(double size, int weight, Color color, {double? height, double? letterSpacing}) =>
    TextStyle(
      fontFamily: 'PlusJakartaSans',
      fontSize: size,
      fontWeight: FontWeight.values[(weight ~/ 100) - 1],
      fontVariations: [FontVariation.weight(weight.toDouble())],
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );

const double _cardMaxWidth = 420;
const double _cardMinHeight = 280;

/// The SIM-shaped wallet card. Draws [data] in its loading, error, no-line or
/// ready form; every form has the same shape and minimum size.
class SimWalletCard extends StatelessWidget {
  const SimWalletCard({
    super.key,
    required this.data,
    required this.onTopUp,
    required this.onManageAccount,
    required this.onRetry,
    required this.onAddLine,
  });

  final SimWalletData data;
  final VoidCallback onTopUp;
  final VoidCallback onManageAccount;
  final VoidCallback onRetry;
  final VoidCallback onAddLine;

  @override
  Widget build(BuildContext context) {
    final Widget content;
    switch (data.phase) {
      case SimWalletPhase.loading:
        content = const _SkeletonContent();
      case SimWalletPhase.error:
        content = _MessageContent(
          key: const Key('sim-card-error'),
          title: data.cardNumber ?? 'Wallet balance',
          message: data.errorMessage!,
          actionLabel: 'Retry',
          onAction: onRetry,
        );
      case SimWalletPhase.noLine:
        content = _MessageContent(
          key: const Key('sim-card-no-line'),
          title: 'No line on this device',
          message: 'Get a SIM or add a line to see your wallet balance and minutes.',
          actionLabel: 'Get a SIM / Add a line',
          onAction: onAddLine,
        );
      case SimWalletPhase.ready:
        content = _ReadyContent(
          data: data,
          onTopUp: onTopUp,
          onManageAccount: onManageAccount,
        );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _cardMaxWidth),
        child: _SimShell(
          muted: data.phase == SimWalletPhase.loading,
          child: content,
        ),
      ),
    );
  }
}

// ── Shape and background ─────────────────────────────────────────────────────

/// The design's 358x280 path with the radius (22) and the cut corner kept at
/// their design size while width and height follow the layout.
Path simCardPath(Size s) {
  final w = s.width, h = s.height;
  return Path()
    ..moveTo(22, 0)
    ..lineTo(w - 49, 0)
    ..quadraticBezierTo(w - 42, 0, w - 37, 5)
    ..lineTo(w - 5, 37)
    ..quadraticBezierTo(w, 42, w, 49)
    ..lineTo(w, h - 22)
    ..quadraticBezierTo(w, h, w - 22, h)
    ..lineTo(22, h)
    ..quadraticBezierTo(0, h, 0, h - 22)
    ..lineTo(0, 22)
    ..quadraticBezierTo(0, 0, 22, 0)
    ..close();
}

class _SimClipper extends CustomClipper<Path> {
  const _SimClipper();
  @override
  Path getClip(Size size) => simCardPath(size);
  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}

class _SimShell extends StatelessWidget {
  const _SimShell({required this.child, required this.muted});
  final Widget child;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    return CustomPaint(
      painter: _ShadowPainter(dark: dark),
      child: ClipPath(
        clipper: const _SimClipper(),
        child: CustomPaint(
          painter: _SimBackgroundPainter(
              muted: muted, flat: dark ? context.colors.walletCard : null),
          foregroundPainter: _SimBorderPainter(dark: dark),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _cardMinHeight),
            child: Padding(padding: const EdgeInsets.all(22), child: child),
          ),
        ),
      ),
    );
  }
}

class _ShadowPainter extends CustomPainter {
  _ShadowPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    // Light: drop-shadow(0 16px 22px rgba(46,12,88,.38)). Dark: a plain
    // black shadow, no purple glow.
    final paint = Paint()
      ..color = dark ? const Color(0x99000000) : const Color(0x612E0C58)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 11);
    canvas.drawPath(simCardPath(size).shift(Offset(0, dark ? 10 : 16)), paint);
  }

  @override
  bool shouldRepaint(covariant _ShadowPainter old) => old.dark != dark;
}

class _SimBackgroundPainter extends CustomPainter {
  _SimBackgroundPainter({required this.muted, this.flat});
  final bool muted;

  /// Dark mode: one flat purple and a single soft highlight, no gradient.
  final Color? flat;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (flat != null) {
      canvas.drawRect(rect, Paint()..color = muted ? const Color(0xFF34284A) : flat!);
      final highlight = Path()
        ..moveTo(size.width * 0.42, 0)
        ..cubicTo(size.width * 0.62, size.height * 0.28, size.width * 0.86,
            size.height * 0.34, size.width, size.height * 0.3)
        ..lineTo(size.width, 0)
        ..close();
      canvas.drawPath(highlight, Paint()..color = Colors.white.withValues(alpha: 0.06));
      return;
    }
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: muted
              ? const [Color(0xFF8C6CB8), Color(0xFF6E4E9E), Color(0xFF5A3F84)]
              : const [SimColors.gradStart, SimColors.brand, SimColors.gradEnd],
          stops: const [0, 0.55, 1],
        ).createShader(rect),
    );
    final bubble = Paint()..color = Colors.white.withValues(alpha: 0.10);
    canvas.drawCircle(Offset(size.width - 58, 70), 96, bubble);
    canvas.drawCircle(Offset(58, size.height - 30), 64, bubble);

    final wave = Path()
      ..moveTo(0, size.height * 0.54)
      ..cubicTo(size.width * 0.2, size.height * 0.39, size.width * 0.42,
          size.height * 0.68, size.width * 0.7, size.height * 0.54)
      ..cubicTo(size.width * 0.85, size.height * 0.46, size.width,
          size.height * 0.46, size.width, size.height * 0.5)
      ..lineTo(size.width, size.height * 0.68)
      ..cubicTo(size.width * 0.75, size.height * 0.6, size.width * 0.5,
          size.height * 0.74, 0, size.height * 0.71)
      ..close();
    canvas.drawPath(wave, Paint()..color = Colors.white.withValues(alpha: 0.08));
    final low = Path()
      ..moveTo(0, size.height * 0.76)
      ..cubicTo(size.width * 0.28, size.height * 0.64, size.width * 0.5,
          size.height * 0.89, size.width * 0.75, size.height * 0.76)
      ..cubicTo(size.width * 0.9, size.height * 0.71, size.width,
          size.height * 0.73, size.width, size.height * 0.74)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(low, Paint()..color = Colors.white.withValues(alpha: 0.05));
  }

  @override
  bool shouldRepaint(covariant _SimBackgroundPainter old) => old.muted != muted || old.flat != flat;
}

class _SimBorderPainter extends CustomPainter {
  _SimBorderPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = simCardPath(Size(size.width - 1, size.height - 1)).shift(const Offset(0.5, 0.5));
    canvas.drawPath(
      inset,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: dark ? 0.14 : 0.28),
    );
  }

  @override
  bool shouldRepaint(covariant _SimBorderPainter old) => old.dark != dark;
}

// ── Ready ────────────────────────────────────────────────────────────────────

class _ReadyContent extends StatelessWidget {
  const _ReadyContent({
    required this.data,
    required this.onTopUp,
    required this.onManageAccount,
  });

  final SimWalletData data;
  final VoidCallback onTopUp;
  final VoidCallback onManageAccount;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 2,
          right: 44,
          child: ExcludeSemantics(
            child: Icon(Icons.contactless_outlined,
                size: 26, color: Colors.white.withValues(alpha: 0.9)),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SimChip(),
                const SizedBox(width: 14),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 40),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Wallet balance',
                            style: jakarta(13, 600, SimColors.label, letterSpacing: 0.26)),
                        const SizedBox(height: 2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 320),
                            child: Text(
                              data.balanceText!,
                              key: ValueKey(data.balanceText),
                              maxLines: 1,
                              style: jakarta(44, 800, Colors.white,
                                  height: 1.05, letterSpacing: -0.44),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (data.cardNumber != null)
              Semantics(
                label: 'Number ${data.cardNumber}',
                excludeSemantics: true,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    data.cardNumber!,
                    key: const Key('sim-card-number'),
                    style: const TextStyle(
                      fontFamily: 'ShareTechMono',
                      fontSize: 22,
                      letterSpacing: 22 * 0.16,
                      color: SimColors.number,
                      shadows: [Shadow(color: Color(0x66000000), offset: Offset(0, 1))],
                    ),
                  ),
                ),
              ),
            if (data.loginNumber != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('Login ${data.loginNumber}',
                    key: const Key('sim-card-login'),
                    style: jakarta(12, 500, SimColors.label)),
              ),
            const SizedBox(height: 16),
            if (data.minutesText != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _InfoPill(icon: Icons.phone_outlined, label: data.minutesText!),
                ],
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Expanded(
                  flex: 10,
                  child: _TopUpButton(emphasize: data.isZero, onPressed: onTopUp),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 12,
                  child: OutlinedButton(
                    key: const Key('sim-card-manage'),
                    onPressed: onManageAccount,
                    style: _cardButtonStyle(
                      foreground: Colors.white,
                      side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.55), width: 1.5),
                      weight: 700,
                    ),
                    child: const FittedBox(
                        fit: BoxFit.scaleDown, child: Text('Manage Account', maxLines: 1)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

ButtonStyle _cardButtonStyle({
  required Color foreground,
  Color? background,
  BorderSide? side,
  required int weight,
}) {
  return ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size.fromHeight(46)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
    backgroundColor: WidgetStatePropertyAll(background ?? Colors.transparent),
    foregroundColor: WidgetStatePropertyAll(foreground),
    overlayColor: WidgetStatePropertyAll(foreground.withValues(alpha: 0.10)),
    textStyle: WidgetStatePropertyAll(jakarta(15, weight, foreground)),
    shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14)))),
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return const BorderSide(color: SimColors.focus, width: 3);
      }
      return side ?? BorderSide.none;
    }),
  );
}

class _TopUpButton extends StatefulWidget {
  const _TopUpButton({required this.emphasize, required this.onPressed});
  final bool emphasize;
  final VoidCallback onPressed;

  @override
  State<_TopUpButton> createState() => _TopUpButtonState();
}

class _TopUpButtonState extends State<_TopUpButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _TopUpButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.emphasize && !reduceMotion) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final button = FilledButton(
      key: const Key('sim-card-top-up'),
      onPressed: widget.onPressed,
      style: _cardButtonStyle(
        foreground: SimColors.topUpText,
        background: SimColors.topUp,
        weight: 800,
      ),
      child: const FittedBox(fit: BoxFit.scaleDown, child: Text('Top Up', maxLines: 1)),
    );
    return Semantics(
      hint: widget.emphasize ? 'Your balance is zero' : null,
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, child) => Transform.scale(
          scale: 1 + 0.04 * Curves.easeInOut.transform(_pulse.value),
          child: child,
        ),
        child: button,
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.white),
          const SizedBox(width: 7),
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: jakarta(12, 600, Colors.white)),
          ),
        ],
      ),
    );
  }
}

// ── Loading / message forms ──────────────────────────────────────────────────

class _SkeletonContent extends StatelessWidget {
  const _SkeletonContent();

  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h, {double r = 8}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(r),
          ),
        );
    return Semantics(
      key: const Key('sim-card-loading'),
      label: 'Loading wallet balance',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              bar(56, 44),
              const SizedBox(width: 14),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                bar(96, 13),
                const SizedBox(height: 8),
                bar(140, 40),
              ]),
            ]),
            const SizedBox(height: 22),
            bar(190, 22),
            const SizedBox(height: 22),
            bar(130, 32, r: 16),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(flex: 10, child: bar(double.infinity, 46, r: 14)),
              const SizedBox(width: 10),
              Expanded(flex: 12, child: bar(double.infinity, 46, r: 14)),
            ]),
          ],
        ),
      ),
    );
  }
}

class _MessageContent extends StatelessWidget {
  const _MessageContent({
    super.key,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _cardMinHeight - 44,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const SimChip(),
            const SizedBox(width: 14),
            Expanded(
              child: Text(title,
                  style: jakarta(15, 700, SimColors.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
          const Spacer(),
          Semantics(
            liveRegion: true,
            child: Text(message, style: jakarta(16, 600, Colors.white, height: 1.35)),
          ),
          const Spacer(),
          FilledButton(
            key: const Key('sim-card-action'),
            onPressed: onAction,
            style: _cardButtonStyle(
              foreground: SimColors.topUpText,
              background: SimColors.topUp,
              weight: 800,
            ),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

// ── SIM chip ─────────────────────────────────────────────────────────────────

/// The gold contact chip (56x44).
class SimChip extends StatelessWidget {
  const SimChip({super.key});

  @override
  Widget build(BuildContext context) => const ExcludeSemantics(
        child: SizedBox(width: 56, height: 44, child: CustomPaint(painter: _ChipPainter())),
      );
}

class _ChipPainter extends CustomPainter {
  const _ChipPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(
        const Rect.fromLTWH(0.5, 0.5, 55, 43), const Radius.circular(8));
    canvas.drawRRect(
      body,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF6E2A0), Color(0xFFD9B25A), Color(0xFFB98A35)],
          stops: [0, 0.5, 1],
        ).createShader(Offset.zero & size),
    );
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x8C8A6420),
    );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xA67A5518);
    canvas.drawPath(
        Path()
          ..moveTo(0.5, 15)
          ..lineTo(17, 15)
          ..quadraticBezierTo(22, 15, 22, 20)
          ..lineTo(22, 24)
          ..quadraticBezierTo(22, 29, 17, 29)
          ..lineTo(0.5, 29),
        line);
    canvas.drawPath(
        Path()
          ..moveTo(55.5, 15)
          ..lineTo(39, 15)
          ..quadraticBezierTo(34, 15, 34, 20)
          ..lineTo(34, 24)
          ..quadraticBezierTo(34, 29, 39, 29)
          ..lineTo(55.5, 29),
        line);
    canvas.drawPath(
        Path()
          ..moveTo(22, 0.5)
          ..lineTo(22, 8)
          ..quadraticBezierTo(22, 12, 26, 12)
          ..lineTo(30, 12)
          ..quadraticBezierTo(34, 12, 34, 8)
          ..lineTo(34, 0.5),
        line);
    canvas.drawPath(
        Path()
          ..moveTo(22, 43.5)
          ..lineTo(22, 36)
          ..quadraticBezierTo(22, 32, 26, 32)
          ..lineTo(30, 32)
          ..quadraticBezierTo(34, 32, 34, 36)
          ..lineTo(34, 43.5),
        line);
    canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(22, 15, 12, 14), const Radius.circular(3)),
        line);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
