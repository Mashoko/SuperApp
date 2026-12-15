import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

class SpeedTestView extends StatelessWidget {
  const SpeedTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.speed,
            size: 80,
            color: context.lightOr(Colors.grey[300]!, AppColors.dark.border),
          ),
          const SizedBox(height: 16),
          Text(
            'Speed Test',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: context.lightOr(Colors.grey[400]!, AppColors.dark.textMuted),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Coming Soon',
            style: TextStyle(
              fontSize: 16,
              color: context.lightOr(Colors.grey[400]!, AppColors.dark.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}
