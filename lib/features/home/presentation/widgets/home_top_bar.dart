import 'package:flutter/material.dart';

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
                        style: jakarta(20, 800, SimColors.ink, height: 1.2),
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
              style: _focusRing(const CircleBorder()),
              icon: const Icon(Icons.notifications_none_rounded,
                  size: 24, color: SimColors.brand),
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
                      color: SimColors.topUp,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Text(count > 9 ? '9+' : '$count',
                        style: jakarta(10, 800, SimColors.topUpText)),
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
        style: _focusRing(const CircleBorder(side: BorderSide(color: Colors.white, width: 2)))
            .copyWith(backgroundColor: const WidgetStatePropertyAll(SimColors.avatarFill)),
        icon: const Icon(Icons.person_rounded, size: 26, color: SimColors.brand),
      ),
    );
  }
}

/// Visible 3px ring when focused from a keyboard or switch device.
ButtonStyle _focusRing(OutlinedBorder shape) => ButtonStyle(
      shape: WidgetStatePropertyAll(shape),
      side: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: SimColors.brand, width: 3)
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
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SimColors.pillBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.account_balance_wallet_outlined, size: 15, color: SimColors.brand),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: jakarta(13, 600, SimColors.brand),
            ),
          ),
        ],
      ),
    );
  }
}
