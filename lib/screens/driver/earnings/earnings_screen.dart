// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../../models/ride_request_model.dart';
import '../../../services/fare_calculation_service.dart';
import '../../../viewmodel/earnings/earnings_view_model.dart';
import '../../../widgets/custom_loading_indicator.dart';

class EarningsScreen extends StatelessWidget {
  const EarningsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => EarningsViewModel(),
      child: Scaffold(
        appBar: AppBar(title: const Text('Earnings')),
        body: Consumer<EarningsViewModel>(
          builder: (context, vm, _) {
            if (vm.isLoading) return const CustomLoadingIndicator();

            final theme = Theme.of(context);
            final fmt = NumberFormat.currency(locale: 'en_US', symbol: '\$');

            return RefreshIndicator(
              onRefresh: vm.refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (vm.errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(vm.errorMessage!,
                          style: const TextStyle(color: Colors.red)),
                    ),
                  // --- Summary Card ---
                  Card(
                    color: theme.primaryColor,
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          Text('Total Earnings',
                              style: TextStyle(
                                  color: theme.colorScheme.onPrimary,
                                  fontSize: 16)),
                          const SizedBox(height: 8),
                          Text(
                            fmt.format(vm.totalEarnings),
                            style: TextStyle(
                              color: theme.colorScheme.onPrimary,
                              fontSize: 36,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          // Breakdown of where the total comes from
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              _breakdownColumn('Fares',
                                  fmt.format(vm.totalFareEarnings),
                                  theme.colorScheme.onPrimary),
                              _breakdownColumn('Tips',
                                  fmt.format(vm.totalTips),
                                  theme.colorScheme.onPrimary),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              _statColumn('Trips', vm.totalTrips.toString(),
                                  theme.colorScheme.onPrimary),
                              _statColumn(
                                  'Hours',
                                  vm.hoursOnline.toStringAsFixed(1),
                                  theme.colorScheme.onPrimary),
                              _statColumn(
                                  'Rating',
                                  vm.rating.toStringAsFixed(1),
                                  theme.colorScheme.onPrimary),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),

                  Text('Recent Trips',
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),

                  if (vm.recentTrips.isEmpty)
                    const Center(child: Text('No completed trips yet.'))
                  else
                    ...vm.recentTrips.map((trip) => _tripCard(context, trip, fmt)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _breakdownColumn(String label, String value, Color color) {
    return Column(
      children: [
        Text(value,
            style: TextStyle(
                color: color, fontSize: 16, fontWeight: FontWeight.bold)),
        Text(label,
            style: TextStyle(color: color.withOpacity(0.8), fontSize: 12)),
      ],
    );
  }

  Widget _statColumn(String label, String value, Color color) {
    return Column(
      children: [
        Text(value,
            style: TextStyle(
                color: color, fontSize: 20, fontWeight: FontWeight.bold)),
        Text(label,
            style: TextStyle(color: color.withOpacity(0.8), fontSize: 12)),
      ],
    );
  }

  Widget _tripCard(BuildContext context, RideRequest trip, NumberFormat fmt) {
    final dateFmt = DateFormat('EEE, MMM d • h:mm a');
    final fare = trip.fare;
    final fareEarnings = FareCalculationService.driverEarnings(fare);
    final platformFee = fare - fareEarnings;
    final tip = FareCalculationService.paidTip(
      tipAmount: trip.tipAmount,
      tipStatus: trip.tipStatus,
    );
    final total = fareEarnings + tip;
    final theme = Theme.of(context);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    trip.destinationAddress.split(',').first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                Text(fmt.format(total),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16,
                        color: Colors.green)),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '${dateFmt.format(trip.createdAt)} • ${trip.distance.toStringAsFixed(1)} mi',
              style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
            ),
            const Divider(height: 16),
            _detailRow('Total fare', fmt.format(fare)),
            _detailRow('Fare share', fmt.format(fareEarnings),
                valueColor: Colors.green),
            _detailRow('Platform fee', '- ${fmt.format(platformFee)}',
                valueColor: Colors.grey),
            if (tip > 0)
              _detailRow('Tip', fmt.format(tip),
                  valueColor: Colors.amber),
            const SizedBox(height: 4),
            _detailRow('Total earned', fmt.format(total),
                isBold: true, valueColor: Colors.green),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value,
      {Color? valueColor, bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
                  color: isBold ? null : Colors.grey[600])),
          Text(value,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
                  color: valueColor)),
        ],
      ),
    );
  }
}
