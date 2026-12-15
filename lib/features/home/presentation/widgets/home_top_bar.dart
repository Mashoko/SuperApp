import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

import 'sim_wallet/sim_wallet_card.dart';

/// Dashboard header: greeting, balance pill, notifications bell and profile.
class HomeTopBar extends StatelessWidget {
  const HomeTopBar({
    super.key,
    required this.greeting,
    required this.walletChipLabel,
    this.notificationCount = 0,
    this.onNotificationsTap,
    this.onAvatarTap,
  });

  /// Full greeting text, e.g. "Hello, Rudo".
  final String greeting;
  final String walletChipLabel;

  /// Unread notifications; the badge is hidden at 0.
  final int notificationCount;
  final VoidCallback? onNotificationsTap;
  final VoidCallback? onAvatarTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        greeting,
                        key: const Key('home-greeting'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: jakarta(20, 800, context.colors.text, height: 1.2),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _WalletChip(label: walletChipLabel),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _BellButton(count: notificationCount, onPressed: onNotificationsTap),
              const SizedBox(width: 6),
              _ProfileButton(onPressed: onAvatarTap),
            ],
          ),
        ),
      ),
    );
  }
}

class _BellButton extends StatelessWidget {
  const _BellButton({required this.count, required this.onPressed});
  final int count;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = count > 0 ? 'Notifications, $count unread' : 'Notifications';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            IconButton(
              key: const Key('home-bell'),
              onPressed: onPressed,
              tooltip: 'Notifications',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              style: _focusRing(context, const CircleBorder()),
              icon: Icon(Icons.notifications_none_rounded,
                  size: 24, color: context.colors.brand),
            ),
            if (count > 0)
              Positioned(
                top: 4,
                right: 2,
                child: IgnorePointer(
                  child: Container(
                    key: const Key('home-bell-badge'),
                    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: context.colors.cta,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: context.colors.page, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Text(count > 9 ? '9+' : '$count',
                        style: jakarta(10, 800, context.colors.onCta)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ProfileButton extends StatelessWidget {
  const _ProfileButton({required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 52,
      height: 52,
      child: IconButton(
        key: const Key('home-profile'),
        onPressed: onPressed,
        tooltip: 'Profile',
        padding: EdgeInsets.zero,
        style: _focusRing(
                context,
                CircleBorder(
                    side: BorderSide(
                        color: context.isDark ? context.colors.border : Colors.white,
                        width: context.isDark ? 1 : 2)))
            .copyWith(backgroundColor: WidgetStatePropertyAll(context.colors.brandSoft)),
        icon: Icon(Icons.person_outline_rounded, size: 26, color: context.colors.brand),
      ),
    );
  }
}

/// Visible 3px ring when focused from a keyboard or switch device.
ButtonStyle _focusRing(BuildContext context, OutlinedBorder shape) => ButtonStyle(
      shape: WidgetStatePropertyAll(shape),
      side: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.focused)
          ? BorderSide(color: context.colors.brand, width: 3)
          : shape.side),
    );

class _WalletChip extends StatelessWidget {
  const _WalletChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('home-balance-pill'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: context.isDark ? context.colors.brandSoft : Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: context.colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.account_balance_wallet_outlined, size: 15, color: context.colors.brand),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: jakarta(13, 600, context.colors.brand),
            ),
          ),
        ],
      ),
    );
  }
}
