import 'dart:async';
import 'dart:ui' as ui;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:leisureryde/app/service_locator.dart';
import 'package:leisureryde/models/ride_request_model.dart';
import 'package:leisureryde/models/saved_places.dart';
import 'package:leisureryde/models/user_profile.dart';
import 'package:leisureryde/screens/shared/account_screen/saved_places_screen.dart';
import 'package:leisureryde/services/auth_service.dart';
import 'package:leisureryde/services/database_service.dart';
import 'package:leisureryde/services/fare_calculation_service.dart';
import 'package:leisureryde/services/place_service.dart';
import 'package:leisureryde/services/ride_service.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:leisureryde/viewmodel/maps/maps_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../screens/user/payment/stripe_checkout.dart';
import '../../services/payment_service.dart';
import '../payment/payment.dart';

enum HomeStep {
  scheduledRide,
  initial,
  routePreview,
  rideTypeSelection,
  vehicleSelection,
  payment,
  findingDriver,
  activeTrip,
}

enum RideType {
  instant,
  scheduled,
}

class HomeViewModel extends ChangeNotifier {
  final _auth = locator<AuthService>();
  final _db = locator<DatabaseService>();
  final _rideService = locator<RideService>();
  final FareCalculationService fareService = locator<FareCalculationService>();
  final MapViewModel mapViewModel = MapViewModel();
  final PaymentViewModel _paymentViewModel = locator<PaymentViewModel>();

  UserProfile? _userProfile;
  UserProfile? get userProfile => _userProfile;

  bool _isLoading = true;
  bool get isLoading => _isLoading;

  bool _isRequestingRide = false;
  bool get isRequestingRide => _isRequestingRide;

  bool _isRefreshing = false;

  String get formattedSchedule {
    if (_scheduledDateTime == null) {
      return "Book for later";
    }

    return DateFormat(
      "EEE, MMM d • h:mm a",
    ).format(_scheduledDateTime!);
  }

  HomeStep _currentStep = HomeStep.initial;
  HomeStep get currentStep => _currentStep;

  String? _selectedVehicle;
  String? get selectedVehicle => _selectedVehicle;

  List<SavedPlace> _savedPlaces = [];
  List<SavedPlace> get savedPlaces => _savedPlaces;

  List<RideDestination> _recentDestinations = [];
  List<RideDestination> get recentDestinations => _recentDestinations;

  BitmapDescriptor? _greenCarIcon;
  final Map<String, Marker> _driverMarkers = {};
  Map<String, Marker> get driverMarkers => _driverMarkers;
  StreamSubscription<QuerySnapshot>? _driverSub;

  String? _rideId;
  String? get currentRideId => _rideId;
  StreamSubscription<DocumentSnapshot>? _rideListener;

  // Cancellation state — set when the driver cancels on the user's behalf
  bool _cancelledByDriver = false;
  bool get cancelledByDriver => _cancelledByDriver;
  String? _cancelledByDriverName;
  String? get cancelledByDriverName => _cancelledByDriverName;

  //Ride Type and Selection

  RideType? _selectedRideType;
  RideType? get selectedRideType => _selectedRideType;

  DateTime? _scheduledDateTime;
  DateTime? get scheduledDateTime => _scheduledDateTime;

  // Tip state - shown first after trip completes, before rating
  bool _showTipDialog = false;
  bool get showTipDialog => _showTipDialog;
  bool _isSubmittingTip = false;
  bool get isSubmittingTip => _isSubmittingTip;
  String? _tipError;
  String? get tipError => _tipError;

  // Tip success confirmation — shown before the rating dialog
  double? _tipSuccessAmount;
  double? get tipSuccessAmount => _tipSuccessAmount;
  String? _tipSuccessDriverName;
  String? get tipSuccessDriverName => _tipSuccessDriverName;
  bool _tipWasAlreadyPaid = false;
  bool get tipWasAlreadyPaid => _tipWasAlreadyPaid;
  bool get hasTipConfirmation =>
      _tipSuccessAmount != null || _tipWasAlreadyPaid;

  // Rating state — set after the trip completes
  bool _showRatingDialog = false;
  bool get showRatingDialog => _showRatingDialog;
  String? _ratingRideId;
  String? _ratingDriverId;
  String? _ratingDriverName;
  String? get ratingRideId => _ratingRideId;
  String? get ratingDriverId => _ratingDriverId;
  String? get ratingDriverName => _ratingDriverName;

  PaymentViewModel get paymentViewModel => _paymentViewModel;

  // ── Voice announcements ──────────────────────────────────────────────────
  final FlutterTts _tts = FlutterTts();
  bool _voiceEnabled = true;
  bool get voiceEnabled => _voiceEnabled;
  RideStatus? _lastAnnouncedStatus;

  void toggleVoice() {
    _voiceEnabled = !_voiceEnabled;
    if (!_voiceEnabled) _tts.stop();
    notifyListeners();
  }

  Future<void> _announceRideStatus(
      RideStatus status, Map<String, dynamic> data) async {
    if (!_voiceEnabled) return;
    String text;
    switch (status) {
      case RideStatus.accepted:
        final name = data['driverName'] as String? ?? 'Your driver';
        text = 'Driver found! $name is on the way to pick you up.';
        break;
      case RideStatus.enroute:
        text = 'Your driver has arrived at the pickup location.';
        break;
      case RideStatus.ongoing:
        text = 'Your trip has started. Enjoy your ride!';
        break;
      case RideStatus.completed:
        text = 'You have arrived. Thanks for riding with LeisureRyde!';
        break;
      case RideStatus.cancelled_by_driver:
        final dName = data['driverName'] as String? ?? 'Your driver';
        text = '$dName has cancelled the ride.';
        break;
      case RideStatus.cancelled:
        text = 'Your ride has been cancelled.';
        break;
      default:
        return;
    }
    await _tts.stop();
    await _tts.speak(text);
  }
  // ────────────────────────────────────────────────────────────────────────

  // SharedPreferences key — only used to persist the rideId across cold starts.
  // The step is ALWAYS derived from Firestore, never from SharedPreferences.
  static const String _kCurrentRideId = 'home_current_ride_id';

  HomeViewModel() {
    _tts.setLanguage('en-US');
    _tts.setSpeechRate(0.45);
    _tts.setVolume(1.0);
    _initialize();
  }

  Future<void> _saveRideId(String? rideId) async {
    final prefs = await SharedPreferences.getInstance();
    if (rideId != null) {
      await prefs.setString(_kCurrentRideId, rideId);
    } else {
      await prefs.remove(_kCurrentRideId);
    }
  }

  Future<String?> _loadSavedRideId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kCurrentRideId);
  }

  Future<void> _initialize() async {
    _isLoading = true;
    notifyListeners();

    try {
      await mapViewModel.initialize();
      await _initializeIcons();

      final uid = _auth.currentUser?.uid;
      if (uid == null) return;

      final results = await Future.wait([
        _db.getUserProfile(uid),
        _db.getSavedPlaces(uid),
        _db.getRecentDestinations(uid),
      ]);
      _userProfile = results[0] as UserProfile;
      _savedPlaces = results[1] as List<SavedPlace>;
      _recentDestinations = results[2] as List<RideDestination>;

      _listenToOnlineDrivers();

      // On cold start, check Firestore first.
      // If Firestore finds nothing, fall back to SharedPreferences rideId
      // to handle the edge case where Firestore is slow.
      await _checkForActiveRide();
    } catch (error, stack) {
      debugPrint("Error initializing HomeViewModel: $error\n$stack");
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> refresh() async {
    await _initialize();
  }

  Future<void> _initializeIcons() async {
    try {
      _greenCarIcon = await getMarkerIcon('assets/icons/bluecar.png', 96);
      if (_greenCarIcon != null) {
        mapViewModel.setDriverIcon(_greenCarIcon!);
      }
    } catch (error, stack) {
      debugPrint("HomeViewModel: failed to load marker icon: $error\n$stack");
    }
  }

  void _onPaymentStateChanged() {
    debugPrint(
        "HomeViewModel: Detected PaymentState change -> ${_paymentViewModel.state}");

    switch (_paymentViewModel.state) {
      case PaymentState.success:
        _currentStep = HomeStep.findingDriver;
        notifyListeners();
        break;
      case PaymentState.failed:
        _currentStep = HomeStep.vehicleSelection;
        notifyListeners();
        break;
      case PaymentState.cancelled:
        _currentStep = HomeStep.vehicleSelection;
        notifyListeners();
        break;
      default:
        notifyListeners();
        break;
    }
  }

  void _listenToOnlineDrivers() {
    _driverSub?.cancel();
    _driverSub = _db.getOnlineDriversStream().listen((snapshot) {
      final markers = <String, Marker>{};
      for (final doc in snapshot.docs) {
        final data = doc.data() as Map<String, dynamic>;
        if (data['latitude'] == null || data['longitude'] == null) continue;
        final id = doc.id;
        final position = LatLng(data['latitude'], data['longitude']);
        markers[id] = Marker(
          markerId: MarkerId(id),
          position: position,
          icon: _greenCarIcon ?? BitmapDescriptor.defaultMarker,
          rotation: (data['heading'] ?? 0.0).toDouble(),
          flat: true,
          anchor: const Offset(0.5, 0.5),
        );
      }
      _driverMarkers
        ..clear()
        ..addAll(markers);
      notifyListeners();
    }, onError: (error) {
      debugPrint('HomeViewModel: online drivers stream error: $error');
    });
  }

  Future<void> selectSavedPlace(BuildContext context, String placeName) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    var place = _savedPlaces.firstWhere(
      (savedPlace) => savedPlace.name == placeName,
      orElse: () => SavedPlace.empty(),
    );

    if (place.id.isEmpty) {
      final newPlace = await Navigator.push<SavedPlace>(
        context,
        MaterialPageRoute(
            builder: (_) => AddSavedPlaceScreen(placeType: placeName)),
      );
      if (newPlace != null) {
        _savedPlaces = await _db.getSavedPlaces(uid);
        place = newPlace;
      } else {
        return;
      }
    }

    final origin = PlaceDetails.fromCurrentPosition(
      LatLng(mapViewModel.currentPosition!.latitude,
          mapViewModel.currentPosition!.longitude),
    );
    final destination = PlaceDetails.fromSavedPlace(place);
    await selectRoute(origin, destination);
  }

  Future<void> selectRecentDestination(RideDestination destination) async {
    if (mapViewModel.currentPosition == null) return;
    final origin = PlaceDetails.fromCurrentPosition(
      LatLng(mapViewModel.currentPosition!.latitude,
          mapViewModel.currentPosition!.longitude),
    );
    final placeDetails = PlaceDetails(
      name: destination.address.split(',').first,
      address: destination.address,
      location: LatLng(destination.latitude, destination.longitude),
    );
    await selectRoute(origin, placeDetails);
  }

  Future<void> selectRoute(PlaceDetails origin, PlaceDetails destination,
      {List<PlaceDetails>? stopOverPoints}) async {
    await mapViewModel.getDirections(
      origin.location,
      destination.location,
      waypoints: stopOverPoints?.map((e) => e.location).toList(),
    );

    if (mapViewModel.directionsResult != null) {
      _currentStep = HomeStep.routePreview;
    } else {
      _currentStep = HomeStep.initial;
    }
    notifyListeners();
  }

  void backToRoutePreview() {
    _currentStep = HomeStep.routePreview;
    notifyListeners();
  }

  void proceedToRideTypeSelection() {
    _currentStep = HomeStep.rideTypeSelection;
    notifyListeners();
  }

  void proceedToVehicleSelection() {
    _currentStep = HomeStep.vehicleSelection;
    notifyListeners();
  }

  void selectVehicle(String vehicleType) {
    _selectedVehicle = vehicleType;
    notifyListeners();
  }

  void cancelRideSelection() {
    mapViewModel.clearRoute();
    _selectedVehicle = null;
    _currentStep = HomeStep.initial;
    _paymentViewModel.resetPayment();
    notifyListeners();
  }

  void cancelPayment() {
    if (_paymentViewModel.state == PaymentState.processing) {
      _paymentViewModel.handlePaymentCancelled();
    }
    _currentStep = HomeStep.vehicleSelection;
    notifyListeners();
  }

  Future<void> proceedToPayment(BuildContext context) async {
    if (_selectedVehicle == null ||
        _userProfile == null ||
        mapViewModel.directionsResult == null) {
      return;
    }

    _currentStep = HomeStep.payment;
    notifyListeners();

    final directionsResult = mapViewModel.directionsResult!;
    if (directionsResult.distanceValue == null ||
        directionsResult.durationValue == null) {
      _currentStep = HomeStep.routePreview;
      notifyListeners();
      return;
    }

    final fares = fareService.calculateFare(
        directionsResult.distanceValue!, directionsResult.durationValue!);
    final estimatedFare = fares.getFareForVehicle(_selectedVehicle!);
    final bookingId =
        'ride_${_userProfile!.uid}_${DateTime.now().millisecondsSinceEpoch}';

    final sessionData = await _paymentViewModel.initializePayment(
      amount: estimatedFare.toStringAsFixed(2),
      currency: 'usd',
      bookingId: bookingId,
    );

    if (sessionData != null &&
        sessionData['checkoutUrl'] != null &&
        context.mounted) {
      final bool? paymentResult = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => StripeCheckoutScreen(
            checkoutUrl: sessionData['checkoutUrl'] as String,
          ),
        ),
      );

      if (paymentResult == true) {
        debugPrint("✅ Payment successful. Creating ride request...");
        _paymentViewModel.handlePaymentSuccess(sessionData['paymentId']);

       if (_selectedRideType == RideType.instant) {
  _currentStep = HomeStep.findingDriver;
} else {
  _currentStep = HomeStep.scheduledRide;
}

notifyListeners();

        await _createRideRequestAfterPayment();
      } else {
        debugPrint("🟡 Payment was cancelled or failed.");
        _paymentViewModel.handlePaymentCancelled();
        _currentStep = HomeStep.vehicleSelection;
        notifyListeners();
      }
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                _paymentViewModel.errorMessage ?? 'Failed to start payment.')),
      );
      _currentStep = HomeStep.vehicleSelection;
      notifyListeners();
    }
  }

  void selectInstantRide() {
    _selectedRideType = RideType.instant;
    _scheduledDateTime = null;
    notifyListeners();
  }

  void selectScheduledRide(DateTime dateTime) {
    _selectedRideType = RideType.scheduled;
    _scheduledDateTime = dateTime;
    notifyListeners();
  }

  Future<void> _createRideRequestAfterPayment() async {
    _isRequestingRide = true;
    notifyListeners();

    try {
      final paymentId = _paymentViewModel.currentPaymentId;
      if (_selectedVehicle == null ||
          _userProfile == null ||
          mapViewModel.directionsResult == null ||
          mapViewModel.currentPosition == null ||
          paymentId == null ||
          _selectedRideType == null) {
        throw Exception("Missing critical data for ride request.");
      }

      final directionsResult = mapViewModel.directionsResult!;
      final fares = fareService.calculateFare(
          directionsResult.distanceValue!, directionsResult.durationValue!);
      final fare = fares.getFareForVehicle(_selectedVehicle!);

      final rideRequest = RideRequest(
        id: '',
        userId: _userProfile!.uid,
        vehicleType: _selectedVehicle!,
        passengerName: _userProfile!.fullName,
        passengerRating: _userProfile!.rating,
        pickupLocation: directionsResult.startLocation,
        destinationLocation: directionsResult.endLocation,
        waypointsLocation: directionsResult.waypointsLocation,
        waypointsAddresses: directionsResult.waypointAddresses,
        rideType: _selectedRideType!,
        scheduledFor: _scheduledDateTime,
        status: _selectedRideType == RideType.instant
            ? RideStatus.pending
            : RideStatus.scheduled,
        estimatedDistanceMeters: directionsResult.distanceValue!,
        estimatedDistanceText: directionsResult.distance!,
        estimatedDurationSeconds: directionsResult.durationValue!,
        estimatedDurationText: directionsResult.duration!,
        estimatedArrivalTime: directionsResult.eta,
        pickupAddress: directionsResult.startAddress,
        destinationAddress: directionsResult.endAddress,
        fare: fare,
        distance: directionsResult.distanceValue! * 0.000621371,
        createdAt: DateTime.now(),
        paymentId: paymentId,
      );

      final newRideId = await _db.createRideRequest(rideRequest);
      if (newRideId == null || newRideId.isEmpty) {
        throw Exception('Ride request was created without an ID.');
      }
      _rideId = newRideId;

      // Save the rideId to SharedPreferences immediately.
      // This is our cold-start safety net.
      await _saveRideId(newRideId);

      _listenForRideStatus(newRideId);
    } catch (error) {
      debugPrint("Error creating ride request: $error");
      _resetRide();
    } finally {
      _isRequestingRide = false;
      notifyListeners();
    }
  }

  void _listenForRideStatus(String rideId) {
    // Always cancel the old listener before attaching a new one.
    // This prevents duplicate listeners stacking up on resume.
    _rideListener?.cancel();
    _rideListener = null;

    debugPrint("🎧 Attaching ride listener for rideId: $rideId");

    _rideListener = _rideService.getRideStream(rideId).listen(
      (snapshot) {
        if (!snapshot.exists) {
          debugPrint("❌ Ride document no longer exists — resetting.");
          _resetRide();
          return;
        }

        final data = snapshot.data() as Map<String, dynamic>;
        final rawStatus = data['status'] ?? 'pending';
        final status = RideStatus.fromString(rawStatus);

        debugPrint(
            "🔥 RIDE STATUS → Raw: '$rawStatus' | Enum: ${status.name} | Step: ${_currentStep.name}");

        if (status != _lastAnnouncedStatus) {
          _lastAnnouncedStatus = status;
          _announceRideStatus(status, data);
        }

        if (status.isTerminal) {
          debugPrint("🛑 Terminal status — resetting ride.");
          if (status == RideStatus.cancelled_by_driver) {
            // Keep the listener alive and re-queue the ride so another driver
            // can accept it. Do NOT call _resetRide() here — that would orphan
            // the pending ride with no one tracking it.
            _cancelledByDriver = true;
            _cancelledByDriverName = data['driverName'] as String?;
            _currentStep = HomeStep.findingDriver;
            _refindDriver(rideId);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_isDisposed) notifyListeners();
            });
            return;
          } else if (status == RideStatus.completed) {
            final driverId = data['driverId'] as String?;
            if (driverId != null) {
              _ratingRideId = rideId;
              _ratingDriverId = driverId;
              _ratingDriverName = data['driverName'] as String?;
              _showTipDialog = true; // tip first, then rating
            }
          }
          _resetRide();
          return;
        }

        // Map pending/scheduled to the correct UI step.
        if (status == RideStatus.pending) {
          if (_currentStep != HomeStep.findingDriver) {
            _currentStep = HomeStep.findingDriver;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_isDisposed) notifyListeners();
            });
          }
          return;
        }

        if (status == RideStatus.scheduled) {
          if (_currentStep != HomeStep.scheduledRide) {
            _currentStep = HomeStep.scheduledRide;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_isDisposed) notifyListeners();
            });
          }
          return;
        }

        // Driver accepted or trip is underway → switch to ActiveTrip card.
        if (status == RideStatus.accepted ||
            status == RideStatus.enroute ||
            status == RideStatus.ongoing) {
          if (_currentStep != HomeStep.activeTrip) {
            debugPrint("✅ Switching to ActiveTripCard.");
            _currentStep = HomeStep.activeTrip;
            _rideId = rideId;

            // Stop showing all online drivers — the assigned driver will be
            // tracked individually by ActiveTripViewModel via updateDriverPosition.
            _driverSub?.cancel();
            _driverMarkers.clear();

            // Enable camera-following without opening a second Firestore listener.
            // ActiveTripViewModel already subscribes to drivers/{id} and calls
            // mapViewModel.updateDriverPosition() on every GPS tick; that method
            // checks _isFollowingDriver to decide whether to move the camera.
            mapViewModel.enableFollowing();

            // Safe notify — schedule after current build frame completes.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_isDisposed) notifyListeners();
            });
          }
        }
      },
      onError: (error) {
        debugPrint("❌ Ride listener error: $error");
      },
    );
  }

  Future<void> cancelRide() async {
    if (_rideId != null) {
      await _rideService.cancelRide(_rideId!, cancelledBy: 'user');
    }
    _resetRide();
  }

  void _resetRide() {
    _rideListener?.cancel();
    _rideListener = null;
    _rideId = null;
    _selectedVehicle = null;
    _lastAnnouncedStatus = null;
    mapViewModel.clearRoute();
    _currentStep = HomeStep.initial;
    _paymentViewModel.resetPayment();
    _saveRideId(null);
    // Resume showing nearby drivers now that no trip is active.
    _listenToOnlineDrivers();
    if (!_isDisposed) notifyListeners();
  }

  Future<void> _checkForActiveRide() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    // Step 1: Ask Firestore if there's an active ride for this user right now.
    String? activeRideId = await _db.getUserCurrentRide(uid);

    // Step 2: If Firestore returns nothing, fall back to the saved rideId.
    // This handles the edge case where the app was killed mid-ride and
    // Firestore hasn't been queried yet.
    if (activeRideId == null || activeRideId.isEmpty) {
      activeRideId = await _loadSavedRideId();
      debugPrint(
          "🔁 Firestore had no active ride. SharedPrefs fallback: $activeRideId");
    }

    if (activeRideId != null && activeRideId.isNotEmpty) {
      // There's an active ride — always re-attach the listener.
      // Do NOT trust the saved step. Let the Firestore listener determine
      // the correct step based on the real ride status.
      _rideId = activeRideId;
      await _saveRideId(activeRideId);
      _listenForRideStatus(activeRideId);

      // Show FindingDriver while we wait for the first listener tick.
      // The listener will immediately correct to activeTrip, scheduledRide, or
      // findingDriver based on the actual Firestore status.
      if (_currentStep == HomeStep.initial) {
        _currentStep = HomeStep.findingDriver;
        notifyListeners();
      }

      debugPrint("✅ Active ride found: $activeRideId");
    } else {
      // No active ride anywhere — make sure we're on the initial screen.
      // But only reset if we're not mid-booking (selecting route/vehicle/payment).
      if (_currentStep == HomeStep.findingDriver ||
          _currentStep == HomeStep.activeTrip) {
        _currentStep = HomeStep.initial;
        notifyListeners();
      }
      debugPrint("ℹ️ No active ride found.");
    }
  }

  /// Called when the app comes back from background or the user returns to this screen.
  Future<void> refreshOnScreenResume() async {
    debugPrint("🔄 refreshOnScreenResume() called");

    // If the profile never loaded (auth wasn't ready or network failed on startup),
    // retry the full initialization before doing anything else.
    if (_userProfile == null) {
      await _initialize();
      return;
    }

    // Re-initialize the map when the user returns from OS Settings after
    // granting location permission (currentPosition will be null until then).
    try {
      if (mapViewModel.currentPosition == null) {
        _isLoading = true;
        notifyListeners();
        await mapViewModel.initialize();
        _isLoading = false;
        notifyListeners();
      } else {
        // Force the map controller to redraw its tiles — fixes the iOS blank/static
        // map that occurs when the GL rendering context is suspended in background.
        await mapViewModel.refreshMap();
      }

      final uid = _auth.currentUser?.uid;
      if (uid == null) return;

      if (_isRefreshing) return;
      _isRefreshing = true;

      try {
        await _checkForActiveRide();
      } finally {
        _isRefreshing = false;
      }
    } catch (error, stack) {
      _isLoading = false;
      debugPrint('HomeViewModel.refreshOnScreenResume failed: $error\n$stack');
      notifyListeners();
    }
  }

  Future<BitmapDescriptor> getMarkerIcon(String path, int width) async {
    final ByteData data = await rootBundle.load(path);
    final ui.Codec codec = await ui
        .instantiateImageCodec(data.buffer.asUint8List(), targetWidth: width);
    final ui.FrameInfo frameInfo = await codec.getNextFrame();
    final byteData =
        await frameInfo.image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.fromBytes(byteData!.buffer.asUint8List());
  }

  void acknowledgeDriverCancellation() {
    _cancelledByDriver = false;
    _cancelledByDriverName = null;
    notifyListeners();
  }

void _refindDriver(rideId) async {
    await _rideService.updateRideStatus(
    rideId,
     "pending"
    );
    notifyListeners();
  }

  /// Charges the tip off-session (no card re-entry) via Cloud Function, then proceeds to rating.
  /// Returns true on success (or already tipped) so the UI can close the dialog.
  Future<bool> submitTip(double tipAmount) async {
    if (_isSubmittingTip) return false;
    if (_ratingRideId == null || tipAmount <= 0) return false;
    _isSubmittingTip = true;
    _tipError = null;
    notifyListeners();
    try {
      final result = await locator<PaymentService>().chargeRideTip(
        rideId: _ratingRideId!,
        tipAmount: tipAmount,
      );
      final status = result['status'] as String?;
      if (status == 'succeeded' || status == 'already_tipped') {
        _tipSuccessAmount = status == 'succeeded' ? tipAmount : null;
        _tipSuccessDriverName = _ratingDriverName;
        _tipWasAlreadyPaid = status == 'already_tipped';
        _showTipDialog = false;
        _tipError = null;
        _showRatingDialog = true; // always follow with rating
        return true;
      }
      if (status == 'requires_action') {
        _tipError = 'Your bank requires extra confirmation for this tip. Please try again later.';
      } else {
        _tipError = 'Tip could not be completed (status: ${status ?? 'unknown'}).';
      }
      return false;
    } on FirebaseFunctionsException catch (e) {
      debugPrint("HomeViewModel: Failed to submit tip: ${e.code} - ${e.message}");
      final msg = (e.message ?? '').toLowerCase();
      if (msg.contains('no saved card')) {
        _tipError =
            'No saved card is available for this ride. This only works for rides paid after the update is deployed.';
      } else if (msg.contains('original payment not found')) {
        _tipError =
            'Could not find the original payment for this ride, so no saved card can be used.';
      } else if (msg.contains('ride not found')) {
        _tipError = 'This ride could not be found. Please try again.';
      } else if (msg.contains('function not found') ||
          msg.contains('not implemented')) {
        _tipError =
            'Tip service is not deployed yet. Deploy the latest Firebase functions, then try again.';
      } else if (e.code == 'failed-precondition' ||
          e.code == 'unauthenticated' ||
          e.code == 'permission-denied' ||
          e.code == 'invalid-argument') {
        _tipError = e.message ?? 'Tip could not be completed.';
      } else {
        _tipError = e.message ?? 'Could not process tip. Please try again.';
      }
      return false;
    } catch (e) {
      debugPrint("HomeViewModel: Failed to submit tip: $e");
      final msg = e.toString();
      _tipError = msg.contains('No saved card')
          ? 'No saved card is available for tipping.'
          : 'Could not process tip. Please try again.';
      return false;
    } finally {
      _isSubmittingTip = false;
      notifyListeners();
    }
  }

  void dismissTipDialog() {
    _showTipDialog = false;
    _tipError = null;
    if (_ratingRideId != null) {
      _showRatingDialog = true;
    }
    notifyListeners();
  }

  void clearTipSuccess() {
    _tipSuccessAmount = null;
    _tipSuccessDriverName = null;
    _tipWasAlreadyPaid = false;
    notifyListeners();
  }

  void dismissRatingDialog() {
    _showRatingDialog = false;
    _ratingRideId = null;
    _ratingDriverId = null;
    _ratingDriverName = null;
    _tipSuccessAmount = null;
    _tipSuccessDriverName = null;
    _tipWasAlreadyPaid = false;
    notifyListeners();
  }

  Future<void> submitRating(double rating) async {
    if (_ratingRideId == null || _ratingDriverId == null) return;
    try {
      await _rideService.submitDriverRating(
        rideId: _ratingRideId!,
        driverId: _ratingDriverId!,
        rating: rating,
      );
    } catch (e) {
      debugPrint("HomeViewModel: Failed to submit rating: $e");
    }
    dismissRatingDialog();
  }

  /// Clears all user-specific state so the next user who logs in gets a
  /// fresh load via [refreshOnScreenResume] → [_initialize].
  /// Called by AccountViewModel.signOut() before Firebase sign-out.
  Future<void> resetUserData() async {
    _driverSub?.cancel();
    _driverSub = null;
    _rideListener?.cancel();
    _rideListener = null;

    await _saveRideId(null);

    _userProfile = null;
    _savedPlaces = [];
    _recentDestinations = [];
    _rideId = null;
    _currentStep = HomeStep.initial;
    _cancelledByDriver = false;
    _cancelledByDriverName = null;
    _showTipDialog = false;
    _showRatingDialog = false;
    _ratingRideId = null;
    _ratingDriverId = null;
    _ratingDriverName = null;
    _driverMarkers.clear();
    mapViewModel.clearLiveRoute();
    mapViewModel.clearBookingRoute();

    notifyListeners();
  }

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    _tts.stop();
    mapViewModel.dispose();
    _driverSub?.cancel();
    _rideListener?.cancel();
    _paymentViewModel.removeListener(_onPaymentStateChanged);
    super.dispose();
  }
}
