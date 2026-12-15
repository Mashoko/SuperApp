import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mvvm_sip_demo/core/app_colors.dart';

import '../otp_code.dart';
import '../viewmodels/registration_viewmodel.dart';

/// The "Enter Verification Code" step. Verifies on its own as soon as six
/// digits are in the field (typed, pasted or autofilled); the button is only a
/// fallback, e.g. to retry the same code after a network error.
class OtpEntryStep extends StatefulWidget {
  const OtpEntryStep({super.key, required this.viewModel});

  final RegistrationViewModel viewModel;

  @override
  State<OtpEntryStep> createState() => _OtpEntryStepState();
}

class _OtpEntryStepState extends State<OtpEntryStep> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _tick;
  bool _wasVerifying = false;

  RegistrationViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    vm.addListener(_onViewModel);
    _startTicker();
  }

  @override
  void dispose() {
    vm.removeListener(_onViewModel);
    _tick?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Redraws the resend countdown once a second while it runs.
  void _startTicker() {
    _tick?.cancel();
    if (vm.resendWait == Duration.zero) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() {});
      if (vm.resendWait == Duration.zero) t.cancel();
    });
  }

  void _onViewModel() {
    if (!mounted) return;
    // After a rejected code, put the cursor back so it can be corrected.
    if (_wasVerifying && !vm.isVerifying && vm.errorMessage != null) {
      _focus.requestFocus();
      _controller.selection =
          TextSelection(baseOffset: 0, extentOffset: _controller.text.length);
    }
    _wasVerifying = vm.isVerifying;
    _startTicker();
  }

  void _onChanged(String value) {
    if (vm.errorMessage != null && value != vm.rejectedCode) vm.clearError();
    if (value.length == otpLength && value != vm.rejectedCode && !vm.isVerifying) {
      _focus.unfocus(); // hide the keyboard while the code is checked
      vm.submitOtp(value);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final code = _controller.text;
    final complete = code.length == otpLength;
    final wait = vm.resendWait;
    final canRetry = complete && !vm.isVerifying && code != vm.rejectedCode;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Enter Verification Code',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        Text(
          'Enter the verification code sent to your WhatsApp.',
          style: TextStyle(fontSize: 16, color: context.lightOr(Colors.grey.shade700, AppColors.dark.textSecondary)),
        ),
        if (vm.maskedPhone != null) ...[
          const SizedBox(height: 4),
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'Sent to '),
              TextSpan(
                text: vm.maskedPhone,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ]),
            key: const Key('otp-destination'),
            style: TextStyle(fontSize: 16, color: Colors.grey.shade800),
          ),
        ],
        const SizedBox(height: 24),
        AutofillGroup(
          child: TextField(
            key: const Key('otp-field'),
            controller: _controller,
            focusNode: _focus,
            autofocus: true,
            enabled: !vm.isVerifying,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: const [OtpInputFormatter()],
            maxLength: otpLength,
            onChanged: _onChanged,
            onSubmitted: (v) => v.length == otpLength ? vm.submitOtp(v) : null,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w600,
              letterSpacing: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            decoration: InputDecoration(
              labelText: 'OTP Code',
              hintText: '••••••',
              counterText: '${code.length}/$otpLength',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              prefixIcon: const Icon(Icons.lock),
              errorText: vm.errorMessage,
              errorMaxLines: 3,
            ),
          ),
        ),
        const SizedBox(height: 8),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: vm.isVerifying
              ? Semantics(
                  key: const Key('otp-verifying'),
                  liveRegion: true,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: primary),
                      ),
                      const SizedBox(width: 12),
                      const Flexible(
                        child: Text(RegistrationViewModel.msgVerifying,
                            style: TextStyle(fontSize: 16)),
                      ),
                    ],
                  ),
                )
              : (vm.statusMessage != null && vm.errorMessage == null)
                  ? Text(vm.statusMessage!,
                      key: const Key('otp-status'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: context.lightOr(Colors.grey.shade700, AppColors.dark.textSecondary)))
                  : const SizedBox.shrink(),
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              key: const Key('otp-change-number'),
              onPressed: vm.isVerifying ? null : vm.reset,
              child: const Text('Change number'),
            ),
            TextButton(
              key: const Key('otp-resend'),
              onPressed: (wait == Duration.zero && !vm.isResending && !vm.isVerifying)
                  ? vm.resendOtp
                  : null,
              child: Text(vm.isResending
                  ? 'Sending…'
                  : wait == Duration.zero
                      ? 'Resend code'
                      : 'Resend code in ${wait.inSeconds + (wait.inMilliseconds % 1000 > 0 ? 1 : 0)}s'),
            ),
          ],
        ),
        const Spacer(),
        // Fallback only: verification starts by itself at six digits. Useful
        // to retry the same code after a connection error.
        ElevatedButton(
          key: const Key('otp-verify-button'),
          onPressed: canRetry ? () => vm.submitOtp(code) : null,
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 15),
          ),
          child: const Text('Verify & Register'),
        ),
      ],
    );
  }
}
