import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/inject.dart';
import '../viewmodels/account_summary_viewmodel.dart';
import 'share_airtime_view.dart';
import 'voucher_recharge_view.dart';

class AccountSummaryView extends StatefulWidget {
  const AccountSummaryView({super.key});

  @override
  State<AccountSummaryView> createState() => _AccountSummaryViewState();
}

class _AccountSummaryViewState extends State<AccountSummaryView> {
  late AccountSummaryViewModel _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = getIt<AccountSummaryViewModel>();
    _viewModel.loadCurrentUser();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _viewModel,
      child: Scaffold(
        backgroundColor: context.lightOr(const Color(0xFFF2F5F9), AppColors.dark.page),
        appBar: AppBar(
          backgroundColor: context.lightOr(Colors.white, AppColors.dark.surface),
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back_ios, color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand)),
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: Text(
            'Account Services',
            style: TextStyle(
              color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
              fontWeight: FontWeight.w400,
              fontSize: 18,
            ),
          ),
          centerTitle: false,
          leadingWidth: 40,
        ),
        body: Consumer<AccountSummaryViewModel>(
          builder: (context, viewModel, child) {
            if (viewModel.loading) {
              return const Center(child: CircularProgressIndicator());
            }

            if (viewModel.error != null) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.wifi_off, size: 48, color: context.lightOr(Colors.grey, AppColors.dark.textSecondary)),
                    const SizedBox(height: 16),
                    Text(
                      viewModel.error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.lightOr(Colors.grey, AppColors.dark.textSecondary)),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: () => viewModel.loadCurrentUser(),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              );
            }

            final data = viewModel.summary;
            final username = data?['username'] as String? ?? '—';
            final alias = data?['alias'] as String? ?? '—';
            final statusRaw = data?['status'];
            final statusStr = statusRaw?.toString().split('.').last ?? 'UNKNOWN';
            final isOk = statusStr == 'SUCCESS' || statusStr == 'INFORMATION';
            final statusColor = isOk ? const Color(0xFF00C853) : Colors.red;

            final numberFormat = NumberFormat('#,##0.00', 'en_US');

            return RefreshIndicator(
              onRefresh: () => viewModel.loadCurrentUser(),
              child: ListView(
                padding: const EdgeInsets.all(20.0),
                children: [
                  // Account Card
                  Container(
                    decoration: BoxDecoration(
                      color: context.lightOr(Colors.white, AppColors.dark.card),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.05),
                          blurRadius: 20,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Profile Header
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 60,
                              height: 60,
                              decoration: BoxDecoration(
                                color: const Color(0xFF00C853),
                                borderRadius: BorderRadius.circular(15),
                              ),
                              child: const Icon(Icons.person_outline,
                                  color: Colors.white, size: 35),
                            ),
                            const SizedBox(width: 15),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Account',
                                  style: TextStyle(
                                    color: context.lightOr(Colors.grey, AppColors.dark.textSecondary),
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  username,
                                  style: TextStyle(
                                    color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
                                    fontSize: 18,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                RichText(
                                  text: TextSpan(
                                    children: [
                                      TextSpan(
                                        text: 'Alias: ',
                                        style: TextStyle(
                                            color: context.lightOr(Colors.grey, AppColors.dark.textSecondary), fontSize: 14),
                                      ),
                                      TextSpan(
                                        text: alias,
                                        style: TextStyle(
                                            color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
                                            fontSize: 14),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 15),

                        // Status Indicator
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            RichText(
                              text: TextSpan(
                                children: [
                                  TextSpan(
                                    text: 'Status: ',
                                    style: TextStyle(
                                        color: statusColor, fontSize: 14),
                                  ),
                                  TextSpan(
                                    text: statusStr,
                                    style: TextStyle(
                                        color: statusColor,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 15),

                        // Balances Section
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color:
                                context.lightOr(const Color(0xFFFCE4EC), AppColors.dark.brandSoft).withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Balances',
                                style: TextStyle(
                                  color: context.lightOr(Colors.grey, AppColors.dark.textSecondary),
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Minutes:',
                                    style: TextStyle(
                                      color: context.lightOr(Colors.grey, AppColors.dark.textSecondary),
                                      fontSize: 16,
                                    ),
                                  ),
                                  Text(
                                    viewModel.formattedMinutes,
                                    style: TextStyle(
                                      color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
                                      fontSize: 16,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'RTGS:',
                                    style: TextStyle(
                                      color: context.lightOr(Colors.grey, AppColors.dark.textSecondary),
                                      fontSize: 16,
                                    ),
                                  ),
                                  viewModel.paymentsLoading
                                      ? SizedBox(
                                          width: 72,
                                          height: 16,
                                          child: LinearProgressIndicator(
                                            borderRadius: BorderRadius.all(Radius.circular(4)),
                                            color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
                                            backgroundColor: context.lightOr(Color(0xFFEDE7F6), AppColors.dark.brandSoft),
                                          ),
                                        )
                                      : Text(
                                          viewModel.paymentsBalance != null
                                              ? '\$${numberFormat.format(viewModel.paymentsBalance)}'
                                              : '—',
                                          style: TextStyle(
                                            color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand),
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 25),

                  // Dashboard Header
                  Text(
                    'My Dashboard',
                    style: TextStyle(
                      fontSize: 16,
                      color: context.lightOr(Colors.grey, AppColors.dark.textSecondary),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 15),

                  // Dashboard Items
                  _buildDashboardItem(
                    icon: Icons.confirmation_number_outlined,
                    title: 'Voucher recharge',
                    iconBgColor: const Color(0xFFE040FB),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const VoucherRechargeView()),
                    ),
                  ),
                  const SizedBox(height: 15),
                  _buildDashboardItem(
                    icon: Icons.send_to_mobile,
                    title: 'Share airtime',
                    iconBgColor: const Color(0xFF00C853),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ShareAirtimeView()),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildDashboardItem({
    required IconData icon,
    required String title,
    required Color iconBgColor,
    required VoidCallback onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.lightOr(Colors.white, AppColors.dark.card),
        borderRadius: BorderRadius.circular(15),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Row(
              children: [
                Container(
                  width: 45,
                  height: 45,
                  decoration: BoxDecoration(
                    color: iconBgColor,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: iconBgColor.withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Icon(icon, color: Colors.white, size: 24),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      color: context.lightOr(Color(0xFF455A64), AppColors.dark.text),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, color: context.lightOr(Color(0xFFBD34D1), AppColors.dark.brand)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
