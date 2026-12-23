import 'package:flutter/material.dart';

/// Shown to the passenger after a tip charge succeeds (or if the ride was
/// already tipped), before the rating dialog opens.
class TipSuccessDialog extends StatelessWidget {
  final double? amount;
  final String? driverName;
  final bool alreadyTipped;
  final VoidCallback onOk;

  const TipSuccessDialog({
    super.key,
    this.amount,
    this.driverName,
    this.alreadyTipped = false,
    required this.onOk,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = driverName != null ? ' $driverName' : ' your driver';

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.green.withOpacity(0.15),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.check_circle,
                  color: Colors.green, size: 48),
            ),
            const SizedBox(height: 20),
            Text(
              alreadyTipped ? 'Tip Already Sent' : 'Tip Sent!',
              style: theme.textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              alreadyTipped
                  ? 'You already left a tip for this ride.$name will receive 100% of it.'
                  : amount != null
                      ? '\$${amount!.toStringAsFixed(2)} sent to$name — 100% goes to them.'
                      : 'Thank you for tipping$name — 100% goes to them.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: Colors.grey[600]),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: theme.colorScheme.onPrimary,
                  minimumSize: const Size(double.infinity, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: onOk,
                child: const Text('OK',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
