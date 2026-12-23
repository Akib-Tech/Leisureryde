import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../app/service_locator.dart';
import '../../models/ride_request_model.dart';
import '../../models/driver_profile.dart';
import '../../services/auth_service.dart';
import '../../services/database_service.dart';
import '../../services/fare_calculation_service.dart';

class EarningsViewModel extends ChangeNotifier {
  final _db = FirebaseFirestore.instance;
  final AuthService _authService = locator<AuthService>();
  final DatabaseService _databaseService = locator<DatabaseService>();

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _earningsSub;

  bool _isLoading = true;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  double _totalEarnings = 0.0;
  double get totalEarnings => _totalEarnings;

  double _totalFareEarnings = 0.0;
  double get totalFareEarnings => _totalFareEarnings;

  double _totalTips = 0.0;
  double get totalTips => _totalTips;

  int _totalTrips = 0;
  int get totalTrips => _totalTrips;

  double _hoursOnline = 0.0;
  double get hoursOnline => _hoursOnline;

  double _rating = 0.0;
  double get rating => _rating;

  List<RideRequest> _recentTrips = [];
  List<RideRequest> get recentTrips => _recentTrips;

  DriverProfile? _driverProfile;
  DriverProfile? get driverProfile => _driverProfile;

  EarningsViewModel() {
    _initialize();
  }

  Future<void> _initialize() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    final uid = _authService.currentUser?.uid;
    if (uid == null) {
      _isLoading = false;
      notifyListeners();
      return;
    }

    // Subscribe to earnings first so a profile lookup failure cannot leave
    // the earnings screen stuck at 0.
    _listenToEarnings(uid);

    try {
      _driverProfile = await _databaseService.getDriverProfile(uid);
      _rating = _driverProfile?.rating ?? 0.0;
    } catch (e) {
      debugPrint("Error loading driver profile for earnings: $e");
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Live listener so newly completed rides and tips appear automatically.
  /// Uses equality filters only (no composite Firestore index required) and
  /// sorts the recent trips client-side.
  void _listenToEarnings(String driverId) {
    _earningsSub?.cancel();
    _earningsSub = _db
        .collection('rideRequests')
        .where('driverId', isEqualTo: driverId)
        .where('status', isEqualTo: 'completed')
        .snapshots()
        .listen(
      (snapshot) {
        _errorMessage = null;
        _applyEarnings(snapshot.docs);
      },
      onError: (e) {
        debugPrint("Error listening to earnings: $e");
        _errorMessage = "Could not load earnings: $e";
        notifyListeners();
      },
    );
  }

  void _applyEarnings(List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    _totalTrips = docs.length;
    _totalFareEarnings = 0.0;
    _totalTips = 0.0;
    for (final doc in docs) {
      final fare = (doc['fare'] as num?)?.toDouble() ?? 0.0;
      _totalFareEarnings += FareCalculationService.driverEarnings(fare);
      // Platform fee applies to fare only; tips go 100% to the driver.
      _totalTips += FareCalculationService.paidTip(
        tipAmount: (doc['tipAmount'] as num?)?.toDouble(),
        tipStatus: doc['tipStatus'] as String?,
      );
    }
    _totalEarnings = _totalFareEarnings + _totalTips;

    // Simple hours logic — based on driver's last online entry
    if (_driverProfile?.lastWentOnlineAt != null) {
      final duration = DateTime.now()
          .difference(_driverProfile!.lastWentOnlineAt!.toDate());
      _hoursOnline = duration.inMinutes / 60.0;
    }

    final sorted = List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(docs)
      ..sort((a, b) {
        final aTime = a['createdAt'] as Timestamp?;
        final bTime = b['createdAt'] as Timestamp?;
        if (aTime == null || bTime == null) return 0;
        return bTime.compareTo(aTime);
      });

    _recentTrips = sorted
        .take(10)
        .map((doc) => RideRequest.fromFirestore(doc))
        .toList();

    notifyListeners();
  }

  Future<void> refresh() async {
    final uid = _authService.currentUser?.uid;
    if (uid != null) {
      try {
        _driverProfile = await _databaseService.getDriverProfile(uid);
        _rating = _driverProfile?.rating ?? 0.0;
      } catch (e) {
        debugPrint("Error refreshing driver profile for earnings: $e");
      }
      _listenToEarnings(uid);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _earningsSub?.cancel();
    _earningsSub = null;
    super.dispose();
  }
}
