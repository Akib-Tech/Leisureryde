import 'package:flutter/material.dart';

class TipDialog extends StatefulWidget {
  final String? driverName;
  final void Function(double tipAmount) onSubmit;
  final VoidCallback? onSkip;
  final bool isSubmitting;
  final String? errorMessage;

  const TipDialog({
    super.key,
    required this.driverName,
    required this.onSubmit,
    required this.onSkip,
    this.isSubmitting = false,
    this.errorMessage,
  });

  @override
  State<TipDialog> createState() => _TipDialogState();
}

class _TipDialogState extends State<TipDialog> {
  final TextEditingController _customController = TextEditingController();

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  double? get _effectiveTip =>
      double.tryParse(_customController.text.trim());

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSubmit = !widget.isSubmitting && _effectiveTip != null && _effectiveTip! > 0;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 420,
            maxHeight: MediaQuery.of(context).size.height * 0.8,
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.volunteer_activism,
                    color: Colors.amber, size: 44),
              ),
              const SizedBox(height: 16),
              Text(
                "Leave a Tip?",
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                widget.driverName != null
                    ? "Show ${widget.driverName} some appreciation"
                    : "Show your driver some appreciation",
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: Colors.grey[600]),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              // Custom tip amount only
              TextField(
                controller: _customController,
                enabled: !widget.isSubmitting,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  hintText: "Enter tip amount",
                  prefixText: "\$ ",
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide:
                        BorderSide(color: theme.primaryColor, width: 2),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (widget.errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  widget.errorMessage!,
                  style: TextStyle(color: Colors.red[700], fontSize: 13),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 20),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: theme.colorScheme.onPrimary,
                  minimumSize: const Size(double.infinity, 50),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  disabledBackgroundColor: theme.disabledColor,
                ),
                onPressed: canSubmit ? () => widget.onSubmit(_effectiveTip!) : null,
                child: widget.isSubmitting
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      )
                    : Text(
                        _effectiveTip != null && _effectiveTip! > 0
                            ? "Tip \$${_effectiveTip!.toStringAsFixed(2)}"
                            : "Select a tip amount",
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: widget.isSubmitting ? null : widget.onSkip,
                child: Text("No thanks",
                    style: TextStyle(color: Colors.grey[600])),
              ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
