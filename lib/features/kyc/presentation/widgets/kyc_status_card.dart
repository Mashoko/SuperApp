import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

import '../kyc_card_content.dart';

/// Status colours. Each one is at least 4.5:1 on the card in its brightness,
/// so it can carry text, not only the icon.
Color kycToneColor(KycTone tone, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  switch (tone) {
    case KycTone.success:
      return dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);
    case KycTone.info:
      return dark ? const Color(0xFFCE93D8) : const Color(0xFF4A148C);
    case KycTone.action:
      return dark ? const Color(0xFFFFB74D) : const Color(0xFFB45309);
    case KycTone.danger:
      return dark ? const Color(0xFFEF9A9A) : const Color(0xFFC62828);
    case KycTone.neutral:
      return dark ? const Color(0xFFCBD5E1) : const Color(0xFF475569);
  }
}

IconData _toneIcon(KycTone tone) {
  switch (tone) {
    case KycTone.success:
      return Icons.verified_user;
    case KycTone.info:
      return Icons.hourglass_top_rounded;
    case KycTone.danger:
      return Icons.gpp_bad_outlined;
    case KycTone.action:
    case KycTone.neutral:
      return Icons.shield_outlined;
  }
}

IconData _targetIcon(KycCardTarget target) {
  switch (target) {
    case KycCardTarget.start:
    case KycCardTarget.form:
      return Icons.badge_outlined;
    case KycCardTarget.status:
      return Icons.fact_check_outlined;
    case KycCardTarget.retry:
      return Icons.refresh_rounded;
  }
}

/// The Profile screen's verification card: status in plain words, what to do
/// next, the reviewer's reason when there is one, and one action.
class KycStatusCard extends StatelessWidget {
  const KycStatusCard({
    super.key,
    required this.content,
    required this.onAction,
  });

  final KycCardContent content;
  final void Function(KycCardTarget target) onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final tone = kycToneColor(content.tone, theme.brightness);
    final onCard = isDark ? Colors.white : const Color(0xFF1A1A2E);
    final muted = isDark ? AppColors.dark.textSecondary : const Color(0xFF475569);
    final c = content;

    return Container(
      key: const Key('kyc-status-card'),
      decoration: BoxDecoration(
        color: isDark ? AppColors.dark.card : Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          if (!isDark)
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 5),
            ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            label: 'Verification status: ${c.statusLabel}',
            excludeSemantics: true,
            child: Row(
              children: [
                Icon(_toneIcon(c.tone), color: tone, size: 24),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: 'Status: ', style: TextStyle(color: onCard)),
                      TextSpan(
                          text: c.statusLabel, style: TextStyle(color: tone)),
                    ]),
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(c.message,
              style: TextStyle(fontSize: 15, height: 1.4, color: muted)),
          if (c.progress != null) ...[
            const SizedBox(height: 12),
            Semantics(
              label: '${c.progress}% complete',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (c.progress! / 100).clamp(0.0, 1.0),
                  minHeight: 6,
                  color: tone,
                  backgroundColor: tone.withValues(alpha: 0.15),
                ),
              ),
            ),
          ],
          if (c.deadline != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.event_outlined, size: 18, color: muted),
                const SizedBox(width: 6),
                Text(c.deadline!,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: onCard)),
              ],
            ),
          ],
          if (c.reason != null && c.reason!.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('kyc-card-reason'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: isDark ? 0.12 : 0.07),
                borderRadius: BorderRadius.circular(12),
                border: Border(left: BorderSide(color: tone, width: 3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('From the reviewer',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: muted)),
                  const SizedBox(height: 4),
                  Text(c.reason!.trim(),
                      style:
                          TextStyle(fontSize: 15, height: 1.4, color: onCard)),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Material(
            color: isDark
                ? AppColors.dark.card
                : const Color(0xFFF5F5F7),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const Key('kyc-card-action'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => onAction(c.target),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: tone.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child:
                            Icon(_targetIcon(c.target), size: 20, color: tone),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(c.actionLabel,
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: onCard)),
                      ),
                      Icon(Icons.chevron_right, color: muted),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
