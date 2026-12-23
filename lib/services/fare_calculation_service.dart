import 'dart:math';

class FareCalculationService {
  static const double _baseFare = 2.75;
  static const double _perMile = 1.25;           // Good base for Comfort
  static const double _perMinute = 0.28;
  static const double _bookingFee = 4.25;
  static const double _minTripEarnings = 6.50;

  static const double taxRate = 0.07;
  static const double driverShareRate = 0.55;

  /// Pre-tax amount from a total that already includes 7% tax.
  static double subtotalFromTotal(double total) => total / (1 + taxRate);

  /// Tax portion of a total that already includes 7% tax.
  static double taxFromTotal(double total) => total - subtotalFromTotal(total);

  /// Driver's 55% share of the total fare.
  static double driverEarnings(double total) => total * driverShareRate;

  /// Returns a tip amount only when it has actually been paid.
  /// Tips go 100% to the driver with no platform charge.
  static double paidTip({double? tipAmount, String? tipStatus}) {
    final tip = tipAmount ?? 0.0;
    if (tip <= 0) return 0.0;
    return tipStatus == 'succeeded' || tipStatus == null ? tip : 0.0;
  }

  // Vehicle type multipliers - optimized for Uber-like pricing
  static const double _leisureComfortMultiplier = 1.0;
  static const double _leisurePlusMultiplier = 1.45;   // ~45% premium (realistic for Comfort/Plus tier)
  static const double _leisureExecMultiplier = 2.65;   // ~165% premium (closer to Uber Black / Exec)

  CalculatedFare calculateFare(int distanceInMeters, int durationInSeconds) {
    double distanceInMiles = distanceInMeters * 0.000621371;
    double durationInMinutes = durationInSeconds / 60;

    // Metered portion — scales with vehicle tier (Uber-consistent behaviour).
    // The booking fee is a fixed platform charge and must NOT be multiplied.
    double meteredFare = _baseFare +
        (distanceInMiles * _perMile) +
        (durationInMinutes * _perMinute);

    // Booking fee is flat per trip regardless of vehicle type, then tax on total.
    double comfortFare = (meteredFare * _leisureComfortMultiplier + _bookingFee) * (1 + taxRate);
    double plusFare    = (meteredFare * _leisurePlusMultiplier    + _bookingFee) * (1 + taxRate);
    double execFare    = (meteredFare * _leisureExecMultiplier    + _bookingFee) * (1 + taxRate);

    return CalculatedFare(
      leisureComfort: max(comfortFare, _minTripEarnings),
      leisurePlus: max(plusFare, _minTripEarnings * 1.8),
      leisureExec: max(execFare, _minTripEarnings * 3.2),
    );
  }
}

class CalculatedFare {
  final double leisureComfort;
  final double leisurePlus;
  final double leisureExec;

  CalculatedFare({
    required this.leisureComfort,
    required this.leisurePlus,
    required this.leisureExec,
  });

  /// Retrieves the fare for a specific vehicle type.
  double getFareForVehicle(String vehicleType) {
    switch (vehicleType) {
      case 'Leisure Comfort':
        return leisureComfort;
      case 'Leisure Plus':
        return leisurePlus;
      case 'Leisure Exec':
        return leisureExec;
      default:
        return leisureComfort;
    }
  }
}