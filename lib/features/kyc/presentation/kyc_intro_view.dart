import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

import 'kyc_form_view.dart';
import 'kyc_form_viewmodel.dart';
import 'kyc_theme.dart';
import 'widgets/kyc_step_indicator.dart';

/// "What you'll need": shown before the form the first time, so people get
/// their ID ready before they start.
class KycIntroView extends StatelessWidget {
  const KycIntroView({super.key, this.viewModel});

  /// For tests: handed to the form. When null the form builds its own.
  final KycFormViewModel? viewModel;

  void _start(BuildContext context) {
    // Replace this screen so Back from the form returns to where they came
    // from, not to this checklist.
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
          builder: (_) => KycFormView(viewModel: viewModel)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = kycTheme(Theme.of(context));
    final scheme = theme.colorScheme;
    final text = theme.textTheme;
    final body = text.bodyLarge?.copyWith(fontSize: 16, height: 1.4);

    return Theme(
      data: theme,
      child: Scaffold(
        appBar: AppBar(title: const Text('Verify your number')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              KycConstrained(
                padding: EdgeInsets.zero,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Before you start",
                        style: text.headlineSmall?.copyWith(
                            fontSize: 24, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Text(
                      'We need to confirm who owns this number. It takes about '
                      '5 minutes, and your progress is saved, so you can stop '
                      'and come back.',
                      style: body?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 20),
                    const _Card(
                      title: "You'll need",
                      children: [
                        _Need(
                          icon: Icons.badge_outlined,
                          title: 'Your national ID card or passport',
                          detail: 'A passport must not be expired.',
                        ),
                        _Need(
                          icon: Icons.home_outlined,
                          title: 'Your home address',
                          detail: 'Street, city or town, and country.',
                        ),
                        _Need(
                          icon: Icons.photo_camera_outlined,
                          title: 'Your phone camera, in good light',
                          detail: 'National ID: front and back. Passport: '
                              'the page with your photo.',
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _Card(
                      title: 'The steps',
                      children: [
                        for (var i = 0; i < kycStepLabels.length; i++)
                          _Step(number: i + 1, label: kycStepLabels[i]),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.lock_outline,
                            size: 20, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Your documents are stored encrypted and are only '
                            'seen by the team that checks them.',
                            style: text.bodyMedium?.copyWith(
                                fontSize: 14, color: scheme.onSurfaceVariant),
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
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: KycConstrained(
            padding: EdgeInsets.zero,
            child: FilledButton(
              key: const Key('kyc-intro-start'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52)),
              onPressed: () => _start(context),
              child: const Text("I'm ready, start"),
            ),
          ),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }
}

class _Need extends StatelessWidget {
  const _Need({required this.icon, required this.title, required this.detail});

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 20, color: scheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: theme.textTheme.bodyLarge
                        ?.copyWith(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(detail,
                    style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 14, color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.label});

  final int number;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.primary,
              shape: BoxShape.circle,
            ),
            child: Text('$number',
                style: TextStyle(
                    color: scheme.onPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label,
                style: theme.textTheme.bodyLarge?.copyWith(fontSize: 16)),
          ),
        ],
      ),
    );
  }
}
