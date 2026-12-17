import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:mvvm_sip_demo/core/di/inject.dart';
import 'package:mvvm_sip_demo/core/routes.dart';
import 'package:mvvm_sip_demo/core/services/otp_auth_service.dart';
import 'package:mvvm_sip_demo/core/theme.dart';
import 'package:mvvm_sip_demo/features/account_summary/presentation/viewmodels/account_summary_viewmodel.dart';
import 'package:mvvm_sip_demo/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:mvvm_sip_demo/features/dialpad/presentation/viewmodels/dialpad_viewmodel.dart';
import 'package:mvvm_sip_demo/features/faq/presentation/viewmodels/faq_viewmodel.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/call_history_widget.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/widgets/kyc_banner.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/widgets/kyc_reminder_sheet.dart';
import 'package:mvvm_sip_demo/features/dash/presentation/widgets/dash_bubble.dart';
import 'package:mvvm_sip_demo/features/dialpad/presentation/views/dialpad_view.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/explore_tab.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/glass_bottom_nav.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/scale_tap_wrapper.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/services_grid_section.dart';
import 'package:mvvm_sip_demo/shared/widgets/maintenance_screen.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/home_top_bar.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/sim_wallet/sim_wallet_card.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/sim_wallet/sim_wallet_data.dart';
import 'package:mvvm_sip_demo/features/kyc/data/kyc_service.dart';
import 'package:mvvm_sip_demo/features/kyc/presentation/kyc_notifications_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/chats_view.dart';
import 'package:mvvm_sip_demo/features/home/presentation/widgets/promotions_carousel.dart';
import 'package:mvvm_sip_demo/features/profile/presentation/views/profile_view.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/viewmodels/shopping_viewmodel.dart';
import 'package:mvvm_sip_demo/features/shopping/presentation/views/shopping_view.dart';

class HomeView extends StatefulWidget {
  const HomeView({super.key});

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  int _currentIndex = 0;
  bool _navVisible = true;

  static const _tabs = [
    GlassNavTab(icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Home'),
    GlassNavTab(
        icon: Icons.explore_outlined, activeIcon: Icons.explore, label: 'Explore'),
    GlassNavTab(
        icon: Icons.storefront_outlined,
        activeIcon: Icons.storefront,
        label: 'Shop'),
    GlassNavTab(
        icon: Icons.person_outline, activeIcon: Icons.person, label: 'Profile'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      Provider.of<AccountSummaryViewModel>(context, listen: false)
          .loadCurrentUser();

      final faqVm = Provider.of<FaqViewModel>(context, listen: false);
      await faqVm.loadCached();
      faqVm.refresh();

      final creds = await getIt<OtpAuthService>().getStoredCredentials();
      final userId = creds?['username'] ?? 'guest';

      if (!mounted) return;

      Provider.of<DashboardViewModel>(context, listen: false)
          .loadDashboard(userId);
      Provider.of<ShoppingViewModel>(context, listen: false).loadCart(userId);

      final dialpad = Provider.of<DialpadViewModel>(context, listen: false);
      dialpad.loadRecents();
      dialpad.loadAccountInfo();
    });
  }

  void _onTabChange(int index) => setState(() => _currentIndex = index);

  void _openDialpadSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.9,
        clipBehavior: Clip.antiAlias,
        decoration: const BoxDecoration(
          borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        ),
        child: const DialpadView(),
      ),
    );
  }

  void _openMaintenance(
      {required String label, required IconData icon, required Color color}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MaintenanceScreen(label: label, icon: icon, color: color),
      ),
    );
  }

  List<GlassNavQuickAction> _quickActions() => [
        GlassNavQuickAction(
          icon: Icons.send_outlined,
          label: 'Send',
          onTap: () => _openMaintenance(
            label: 'Send Money',
            icon: Icons.send_outlined,
            color: WunzaColors.glidePrimary,
          ),
        ),
        GlassNavQuickAction(
          icon: Icons.chat_bubble_outline,
          label: 'Messages',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ChatsView()),
          ),
        ),
        GlassNavQuickAction(
          icon: Icons.payments_outlined,
          label: 'Pay',
          onTap: () => _openMaintenance(
            label: 'Payments',
            icon: Icons.payments_outlined,
            color: const Color(0xFF2E7D32),
          ),
        ),
      ];

  bool _onScrollNotification(UserScrollNotification notification) {
    if (notification.direction == ScrollDirection.reverse && _navVisible) {
      setState(() => _navVisible = false);
    } else if (notification.direction == ScrollDirection.forward &&
        !_navVisible) {
      setState(() => _navVisible = true);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = context.isDark;
    // Shows a pending KYC reminder once, after the first frame.
    return KycReminderHost(
      child: Scaffold(
        body: Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: _currentIndex == 0 || dark
                      ? [c.page, c.page]
                      : const [WunzaColors.glideNeutral, Color(0xFFE8E8ED)],
                ),
              ),
            ),
            Positioned(
              top: _currentIndex == 0 ? -96 : -80,
              right: _currentIndex == 0 ? -76 : -60,
              child: Container(
                width: _currentIndex == 0 ? 230 : 220,
                height: _currentIndex == 0 ? 230 : 220,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _currentIndex == 0 || dark
                      ? c.pageAccent
                      : WunzaColors.glidePrimary.withValues(alpha: 0.08),
                ),
              ),
            ),
            SafeArea(
              bottom: false,
              child: NotificationListener<UserScrollNotification>(
                onNotification: _onScrollNotification,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  transitionBuilder: (child, animation) =>
                      FadeTransition(opacity: animation, child: child),
                  child: Container(
                    key: ValueKey<int>(_currentIndex),
                    child: _buildCurrentTab(),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 18 + MediaQuery.of(context).padding.bottom,
              child: Center(
                child: SizedBox(
                  width: (MediaQuery.of(context).size.width - 28)
                      .clamp(0.0, 420.0)
                      .toDouble(),
                  child: GlassBottomNav(
                    tabs: _tabs,
                    activeIndex: _currentIndex,
                    onTabSelected: _onTabChange,
                    onDialerTap: _openDialpadSheet,
                    quickActions: _quickActions(),
                    visible: _navVisible,
                  ),
                ),
              ),
            ),
            Positioned(
              right: 16,
              bottom: 18 + 96 + 16 + MediaQuery.of(context).padding.bottom,
              child: const DashBubble(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCurrentTab() {
    switch (_currentIndex) {
      case 0:
        return _GlideHomeTab(
          onGoShop: () => _onTabChange(2),
          onGoCart: () => Navigator.pushNamed(context, Routes.cart),
        );
      case 1:
        return const ExploreTab();
      case 2:
        return ShoppingView(onBack: () => _onTabChange(0));
      case 3:
        return const ProfileView(embeddedInMainShell: true);
      default:
        return _GlideHomeTab(
          onGoShop: () => _onTabChange(2),
          onGoCart: () => Navigator.pushNamed(context, Routes.cart),
        );
    }
  }
}

// ── Home tab ───────────────────────────────────────────────────────────────────

class _GlideHomeTab extends StatefulWidget {
  const _GlideHomeTab({
    required this.onGoShop,
    required this.onGoCart,
  });

  final VoidCallback onGoShop;
  final VoidCallback onGoCart;

  @override
  State<_GlideHomeTab> createState() => _GlideHomeTabState();
}

class _GlideHomeTabState extends State<_GlideHomeTab> {
  int _unreadNotifications = 0;

  @override
  void initState() {
    super.initState();
    _loadUnread();
  }

  /// Unread count for the bell badge, from the notifications endpoint. A
  /// failure (offline, signed out) leaves the badge as it was.
  Future<void> _loadUnread() async {
    try {
      final page = await getIt<KycService>().listNotifications();
      if (mounted) setState(() => _unreadNotifications = page.unread);
    } catch (_) {}
  }

  Future<void> _openNotifications() async {
    await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const KycNotificationsView()));
    _loadUnread();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<ShoppingViewModel, AccountSummaryViewModel>(
      builder: (context, shoppingVM, accountVM, _) {
        final cartCount = (shoppingVM.cart['items'] as List?)?.length ?? 0;
        final wallet = SimWalletData.fromAccount(
          loading: accountVM.loading || accountVM.paymentsLoading,
          error: accountVM.error,
          displayName: accountVM.displayName,
          alias: accountVM.alias,
          username: accountVM.username,
          voiceBalanceNano: accountVM.voiceBalanceNano,
          moneyBalance: accountVM.paymentsBalance,
        );

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 200),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              HomeTopBar(
                greeting: wallet.greeting,
                walletChipLabel: wallet.pillText,
                notificationCount: _unreadNotifications,
                onNotificationsTap: _openNotifications,
                onAvatarTap: () => Navigator.pushNamed(context, Routes.profile),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const KycBanner(margin: EdgeInsets.only(bottom: 16)),
                    const SizedBox(height: 6),
                    GestureDetector(
                      // Long-press refresh, kept from the previous card.
                      onLongPress: accountVM.loadCurrentUser,
                      child: SimWalletCard(
                        data: wallet,
                        onTopUp: () => _launchTopUp(context),
                        onManageAccount: () =>
                            Navigator.pushNamed(context, Routes.profile),
                        onRetry: accountVM.loadCurrentUser,
                        onAddLine: () =>
                            Navigator.pushNamed(context, Routes.registration),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _CardActionsRow(
                      cartCount: cartCount,
                      onCart: widget.onGoCart,
                      refreshing: accountVM.loading,
                      onRefresh: () {
                        accountVM.loadCurrentUser();
                        _loadUnread();
                      },
                    ),
                    const SizedBox(height: 24),
                    _QuickServicesRow(onGoShop: widget.onGoShop),
                    const SizedBox(height: 28),
                    Text('All services',
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 12),
                    const ServicesGridSection(),
                    const SizedBox(height: 28),
                    GlidePromotionsCarousel(
                        apiBanners: shoppingVM.banners,
                        onBannerTap: (_) => widget.onGoShop()),
                    const SizedBox(height: 28),
                    const CallHistoryWidget(),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Actions that used to live on the dashboard card's header: the cart
/// shortcut (it was the bell) and a visible refresh.
class _CardActionsRow extends StatelessWidget {
  const _CardActionsRow({
    required this.cartCount,
    required this.onCart,
    required this.refreshing,
    required this.onRefresh,
  });

  final int cartCount;
  final VoidCallback onCart;
  final bool refreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = OutlinedButton.styleFrom(
      foregroundColor: c.brand,
      side: BorderSide(color: c.border),
      backgroundColor: c.surface,
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: jakarta(14, 600, c.brand),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('home-cart'),
                onPressed: onCart,
                style: style,
                icon: const Icon(Icons.shopping_cart_outlined, size: 18),
                label: Text(cartCount > 0 ? 'Cart · $cartCount' : 'Cart'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('home-refresh'),
                onPressed: refreshing ? null : onRefresh,
                style: style,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(refreshing ? 'Refreshing…' : 'Refresh'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Quick services row ─────────────────────────────────────────────────────────

class _QuickServicesRow extends StatelessWidget {
  const _QuickServicesRow({required this.onGoShop});

  final VoidCallback onGoShop;

  @override
  Widget build(BuildContext context) {
    final actions = <_QA>[
      _QA(
        icon: Icons.call_outlined,
        label: 'Call',
        color: WunzaColors.glidePrimary,
        onTap: () => Navigator.pushNamed(context, Routes.calling),
      ),
      _QA(
        icon: Icons.storefront_outlined,
        label: 'Shop',
        color: WunzaColors.glideAccent,
        onTap: onGoShop,
      ),
      _QA(
        icon: Icons.receipt_long_outlined,
        label: 'Bills',
        color: const Color(0xFF0288D1),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => const MaintenanceScreen(
              label: 'Utility Bills',
              icon: Icons.receipt_long_outlined,
              color: Color(0xFF0288D1),
              comingSoon: true,
            ),
          ),
        ),
      ),
      _QA(
        icon: Icons.payments_outlined,
        label: 'Pay',
        color: const Color(0xFF2E7D32),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => const MaintenanceScreen(
              label: 'Payments',
              icon: Icons.payments_outlined,
              color: Color(0xFF2E7D32),
            ),
          ),
        ),
      ),
      _QA(
        icon: Icons.history_outlined,
        label: 'History',
        color: const Color(0xFF5D4037),
        onTap: () => Navigator.pushNamed(context, Routes.callHistory),
      ),
      _QA(
        icon: Icons.manage_accounts_outlined,
        label: 'Account',
        color: const Color(0xFF7B1FA2),
        onTap: () => Navigator.pushNamed(context, Routes.profile),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Quick services', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        SizedBox(
          height: 88,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            itemCount: actions.length,
            separatorBuilder: (_, __) => const SizedBox(width: 16),
            itemBuilder: (_, i) => _QuickActionTile(qa: actions[i]),
          ),
        ),
      ],
    );
  }
}

class _QA {
  const _QA({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
}

class _QuickActionTile extends StatelessWidget {
  const _QuickActionTile({required this.qa});
  final _QA qa;

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    final accent = qa.color.on(context);
    return ScaleTapWrapper(
      onTap: qa.onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                // Dark: an elevated tile with the service colour only on the icon.
                color: dark ? context.colors.surface : qa.color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                    color: dark ? context.colors.border : qa.color.withValues(alpha: 0.18), width: 1),
              ),
              child: Icon(qa.icon, color: accent, size: 26),
            ),
            const SizedBox(height: 8),
            Text(
              qa.label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(fontWeight: FontWeight.w600, color: context.colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Helpers ────────────────────────────────────────────────────────────────────

Future<void> _launchTopUp(BuildContext context) async {
  const url = 'https://selfservice.ai.co.zw/';
  final uri = Uri.parse(url);
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } else if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Could not open $url')));
  }
}

