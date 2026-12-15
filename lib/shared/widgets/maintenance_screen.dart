import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

class MaintenanceScreen extends StatelessWidget {
  const MaintenanceScreen({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    this.comingSoon = false,
  });

  final String label;
  final IconData icon;
  final Color color;

  /// Shows "Coming soon" instead of "Under Maintenance", for features that
  /// are not launched yet rather than temporarily down.
  final bool comingSoon;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(label),
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 100,
                height: 100,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                    comingSoon ? icon : Icons.engineering_outlined,
                    size: 52,
                    color: color.on(context)),
              ),
              const SizedBox(height: 28),
              Text(
                comingSoon ? 'Coming soon' : 'Under Maintenance',
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                comingSoon
                    ? '$label is coming soon. Nothing is charged here yet.'
                    :'$label is currently under maintenance. '
                        "We're working hard to bring it to you soon.",
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: context.lightOr(Colors.grey, AppColors.dark.textSecondary)),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 36),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back),
                label: const Text('Go Back'),
                style: FilledButton.styleFrom(
                  backgroundColor: context.lightOr(color, AppColors.dark.brandFill),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 28, vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
