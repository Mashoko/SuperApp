// What the Profile verification card says for each state. Kept free of
// widgets so every state's wording can be tested on its own.

import '../data/kyc_models.dart';
import 'kyc_labels.dart';

/// How the card is coloured: one meaning per tone.
enum KycTone {
  /// Nothing needed yet, or still loading.
  neutral,

  /// Waiting on a reviewer.
  info,

  /// Verified.
  success,

  /// The user has something to do.
  action,

  /// Not approved, or shop and payments are paused.
  danger,
}

/// Where the card's button leads.
enum KycCardTarget {
  /// The "What you'll need" screen, then the form.
  start,

  /// Straight into the form, at the step the user left.
  form,

  /// The Verification screen (status, history, updates).
  status,

  /// Reload the status.
  retry,
}

class KycCardContent {
  const KycCardContent({
    required this.statusLabel,
    required this.message,
    required this.tone,
    required this.actionLabel,
    required this.target,
    this.reason,
    this.deadline,
    this.progress,
  });

  /// Plain words, never a raw code like NOT_SUBMITTED.
  final String statusLabel;
  final String message;
  final KycTone tone;
  final String actionLabel;
  final KycCardTarget target;

  /// The reviewer's words, shown in a box under the message.
  final String? reason;

  /// "Complete by 23 December 2026", only once KYC is launched.
  final String? deadline;

  /// 0–100 while the user is part way through.
  final int? progress;
}

const kycCardLoading = KycCardContent(
  statusLabel: 'Checking…',
  message: 'Loading your verification status.',
  tone: KycTone.neutral,
  actionLabel: 'Open verification',
  target: KycCardTarget.status,
);

KycCardContent kycCardContent(KycStatus? status,
    {String? error, bool signedOut = false}) {
  if (status == null && signedOut) {
    return const KycCardContent(
      statusLabel: 'Sign in needed',
      message: "We couldn't confirm your sign-in, so your status can't load.",
      tone: KycTone.action,
      actionLabel: 'Sign in again',
      target: KycCardTarget.status,
    );
  }
  if (status == null) {
    if (error == null) return kycCardLoading;
    return const KycCardContent(
      statusLabel: "Couldn't load",
      message: "We couldn't load your verification status. Check your "
          'connection and try again.',
      tone: KycTone.neutral,
      actionLabel: 'Try again',
      target: KycCardTarget.retry,
    );
  }

  final deadline = status.launched && status.deadline != null
      ? 'Complete by ${kycLocalDate(status.deadline!)}'
      : null;
  final label = kycStatusLabel(status.status);

  switch (status.status) {
    case 'APPROVED':
      return KycCardContent(
        statusLabel: label,
        message: 'Your number is verified. Nothing else to do.',
        tone: KycTone.success,
        actionLabel: 'View details',
        target: KycCardTarget.status,
      );
    case 'PENDING_REVIEW':
      return KycCardContent(
        statusLabel: label,
        message: "We're checking your details. We'll let you know as soon "
            "as it's done.",
        tone: KycTone.info,
        actionLabel: 'View what you sent',
        target: KycCardTarget.status,
      );
    case 'REQUIRES_CORRECTION':
      return KycCardContent(
        statusLabel: label,
        message: 'A reviewer asked you to fix something before they can '
            'approve it.',
        tone: KycTone.action,
        actionLabel: 'Fix my details',
        target: KycCardTarget.form,
        reason: status.correctionNotes,
        deadline: deadline,
      );
    case 'REJECTED':
      return KycCardContent(
        statusLabel: label,
        message: "Your verification wasn't approved. You can send it again "
            'with corrected details.',
        tone: KycTone.danger,
        actionLabel: 'Try again',
        target: KycCardTarget.form,
        reason: status.rejectionReason,
        deadline: deadline,
      );
    case 'EXPIRED':
      return KycCardContent(
        statusLabel: label,
        message: 'Your ID document has expired. Add a valid one to stay '
            'verified.',
        tone: KycTone.action,
        actionLabel: 'Update my ID',
        target: KycCardTarget.form,
        deadline: deadline,
      );
    case 'RESTRICTED':
      return KycCardContent(
        statusLabel: label,
        message: 'Shop and payments are paused until you verify your number. '
            'Calls still work.',
        tone: KycTone.danger,
        actionLabel: 'Verify now',
        target: status.progress > 0 ? KycCardTarget.form : KycCardTarget.start,
        progress: status.progress > 0 ? status.progress : null,
      );
    case 'IN_PROGRESS':
      final left = status.outstanding.length;
      return KycCardContent(
        statusLabel: label,
        message: left > 0
            ? 'You\'re ${status.progress}% done. $left '
                '${left == 1 ? 'item' : 'items'} left before you can send it.'
            : 'Everything is filled in. Check it and send it for review.',
        tone: status.launched ? KycTone.action : KycTone.neutral,
        actionLabel: 'Continue verification',
        target: KycCardTarget.form,
        deadline: deadline,
        progress: status.progress,
      );
    default: // NOT_STARTED
      return KycCardContent(
        statusLabel: label,
        message: status.launched
            ? 'Required for every registered number. It takes about 5 '
                'minutes with your ID card or passport.'
            : 'Confirm that this number is yours. It takes about 5 minutes '
                'with your ID card or passport.',
        tone: status.launched ? KycTone.action : KycTone.neutral,
        actionLabel: 'Start verification',
        target: KycCardTarget.start,
        deadline: deadline,
      );
  }
}
