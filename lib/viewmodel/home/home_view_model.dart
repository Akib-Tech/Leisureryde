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
import 'package:leisureryde/services/directions_service.dart';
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

  // Multiple rides can be active at once. All active/scheduled rides are
  // tracked here keyed by ride id; _selectedRideId is whichever one is
  // currently shown in the bottom card and on the map.
  final Map<String, RideRequest> _activeRides = {};
  final Map<String, StreamSubscription<DocumentSnapshot>> _rideSubscriptions = {};
  final Map<String, RideStatus> _lastAnnouncedStatusByRide = {};
  final Map<String, DirectionsResult> _rideRoutes = {};
  String? _selectedRideId;

  List<RideRequest> get activeRides =>
      _activeRides.values.toList(growable: false);
  RideRequest? get selectedActiveRide =>
      _selectedRideId != null ? _activeRides[_selectedRideId] : null;
  String? get currentRideId => _selectedRideId;
  bool get hasActiveRides => _activeRides.isNotEmpty;

  /// True while the booking flow (Where To -> payment) is on screen.
  bool get isBookingFlow =>
      _currentStep == HomeStep.initial ||
      _currentStep == HomeStep.routePreview ||
      _currentStep == HomeStep.rideTypeSelection ||
      _currentStep == HomeStep.vehicleSelection ||
      _currentStep == HomeStep.payment;

  /// True when the user explicitly tapped "Book another ride" while one or
  /// more rides are already active. Keeps resume/cold-start logic from
  /// yanking them out of the booking flow back to the selected ride.
  bool _isBookingNewRide = false;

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

  // SharedPreferences keys — persist the active ride ids and which one was
  // selected across cold starts. The step is ALWAYS derived from Firestore,
  // never from SharedPreferences.
  static const String _kCurrentRideId = 'home_current_ride_id';
  static const String _kActiveRideIds = 'home_active_ride_ids';

  HomeViewModel() {
    _tts.setLanguage('en-US');
    _tts.setSpeechRate(0.45);
    _tts.setVolume(1.0);
    _initialize();
  }

  Future<void> _saveActiveRideState() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = _activeRides.keys.toList();
    if (ids.isEmpty) {
      await prefs.remove(_kActiveRideIds);
    } else {
      await prefs.setStringList(_kActiveRideIds, ids);
    }
    if (_selectedRideId != null && _selectedRideId!.isNotEmpty) {
      await prefs.setString(_kCurrentRideId, _selectedRideId!);
    } else {
      await prefs.remove(_kCurrentRideId);
    }
  }

  Future<String?> _loadSavedRideId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kCurrentRideId);
  }

  Future<List<String>> _loadSavedRideIds() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = <String>[];
    final selected = prefs.getString(_kCurrentRideId);
    if (selected != null && selected.isNotEmpty) saved.add(selected);
    for (final id in prefs.getStringList(_kActiveRideIds) ?? const <String>[]) {
      if (id.isNotEmpty && !saved.contains(id)) saved.add(id);
    }
    return saved;
  }

  Future<void> _initialize() async {
    _isLoading = true;
    notifyListeners();

    await mapViewModel.initialize();
    await _initializeIcons();

    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      _isLoading = false;
      notifyListeners();
      return;
    }

    try {
      final results = await Future.wait([
        _db.getUserProfile(uid),
        _db.getSavedPlaces(uid),
        _db.getRecentDestinations(uid),
      ]);
      _userProfile = results[0] as UserProfile;
      _savedPlaces = results[1] as List<SavedPlace>;
      _recentDestinations = results[2] as List<RideDestination>;

      _ensureOnlineDriversListening();

      // On cold start, check Firestore first.
      // If Firestore finds nothing, fall back to SharedPreferences rideIds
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
    _greenCarIcon = await getMarkerIcon('assets/icons/bluecar.png', 96);
    mapViewModel.setDriverIcon(_greenCarIcon!);
  }

  void _onPaymentStateChanged() {
    debugPrint(
        "HomeViewModel: Detected PaymentState change -> ${_paymentViewModel.state}");

    switch (_paymentViewModel.state) {
      case PaymentState.success:
        // When booking an additional ride, stay on the payment card (showing
        // the loading state driven by _isRequestingRide) until the new ride
        // document exists. Otherwise FindingDriverCard would briefly point at
        // the previously selected ride.
        if (!_isBookingNewRide || _selectedRideId == null) {
          _currentStep = HomeStep.findingDriver;
        }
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

  void _ensureOnlineDriversListening() {
    if (_driverSub != null) return;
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
      if (!_isDisposed) notifyListeners();
    }, onError: (error) {
      debugPrint("HomeViewModel: Online drivers stream error: $error");
    });
  }

  void _stopOnlineDriversListening() {
    _driverSub?.cancel();
    _driverSub = null;
    _driverMarkers.clear();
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
    _selectedRideType = null;
    _scheduledDateTime = null;
    _paymentViewModel.resetPayment();

    // If this booking flow was started from an active ride, cancelling it
    // returns to that ride instead of dropping to the Where To card.
    if (_isBookingNewRide &&
        _selectedRideId != null &&
        _activeRides.containsKey(_selectedRideId)) {
      _isBookingNewRide = false;
      final ride = _activeRides[_selectedRideId]!;
      _currentStep = _stepForRideStatus(ride.status);
      _applyMapStateForSelectedRide();
    } else {
      _currentStep = HomeStep.initial;
    }
    notifyListeners();
  }

  /// Leaves the currently displayed ride (keeping it active in the
  /// background) and opens the booking flow so the passenger can register
  /// for another ride.
  void startNewBooking() {
    _isBookingNewRide = true;
    _selectedVehicle = null;
    _selectedRideType = null;
    _scheduledDateTime = null;
    _paymentViewModel.resetPayment();
    mapViewModel.clearRoute();
    _ensureOnlineDriversListening();
    _currentStep = HomeStep.initial;
    notifyListeners();
  }

  /// Switches which active ride is shown in the bottom card and on the map.
  /// Other active rides keep updating in the background via their own
  /// Firestore document subscriptions.
  void selectActiveRide(String rideId) {
    if (!_activeRides.containsKey(rideId)) return;
    if (_selectedRideId == rideId && !_isBookingNewRide && !isBookingFlow) {
      return;
    }
    if (isBookingFlow) {
      _selectedVehicle = null;
      _selectedRideType = null;
      _scheduledDateTime = null;
      _paymentViewModel.resetPayment();
    }
    _selectedRideId = rideId;
    _isBookingNewRide = false;
    final ride = _activeRides[rideId]!;
    _currentStep = _stepForRideStatus(ride.status);
    _applyMapStateForSelectedRide();
    _saveActiveRideState();
    notifyListeners();
  }

  HomeStep _stepForRideStatus(RideStatus status) {
    switch (status) {
      case RideStatus.scheduled:
        return HomeStep.scheduledRide;
      case RideStatus.accepted:
      case RideStatus.enroute:
      case RideStatus.ongoing:
        return HomeStep.activeTrip;
      case RideStatus.pending:
      default:
        return HomeStep.findingDriver;
    }
  }

  /// Rebuilds the map overlays for whichever ride is currently selected,
  /// without touching the other active rides' Firestore subscriptions.
  void _applyMapStateForSelectedRide() {
    final ride = selectedActiveRide;
    mapViewModel.clearRoute();
    if (ride == null) {
      _ensureOnlineDriversListening();
      return;
    }
    switch (ride.status) {
      case RideStatus.accepted:
      case RideStatus.enroute:
        _restoreCachedRoute(ride.id);
        _stopOnlineDriversListening();
        mapViewModel.enableFollowing();
        break;
      case RideStatus.ongoing:
        _stopOnlineDriversListening();
        mapViewModel.enableFollowing();
        break;
      case RideStatus.pending:
      case RideStatus.scheduled:
        _restoreCachedRoute(ride.id);
        _ensureOnlineDriversListening();
        break;
      default:
        _ensureOnlineDriversListening();
        break;
    }
  }

  void _restoreCachedRoute(String rideId) {
    final route = _rideRoutes[rideId];
    if (route != null) {
      mapViewModel.showBookingRoute(route);
    }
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

        if (!_isBookingNewRide || _selectedRideId == null) {
          _currentStep = _selectedRideType == RideType.instant
              ? HomeStep.findingDriver
              : HomeStep.scheduledRide;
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

      final createdRide = rideRequest.copyWith(id: newRideId);
      _activeRides[newRideId] = createdRide;
      _rideRoutes[newRideId] = directionsResult;
      _lastAnnouncedStatusByRide[newRideId] = createdRide.status;
      _selectedRideId = newRideId;
      _isBookingNewRide = false;

      // Reset the booking draft (keep the map showing this ride's route).
      _selectedVehicle = null;
      _selectedRideType = null;
      _scheduledDateTime = null;
      _paymentViewModel.resetPayment();

      // Save the active ride ids to SharedPreferences immediately.
      // This is our cold-start safety net.
      await _saveActiveRideState();

      _currentStep = _stepForRideStatus(createdRide.status);
      _applyMapStateForSelectedRide();
      _listenForRideStatus(newRideId);
    } catch (error) {
      debugPrint("Error creating ride request: $error");
      _handleBookingFailure();
    } finally {
      _isRequestingRide = false;
      notifyListeners();
    }
  }

  void _handleBookingFailure() {
    _isBookingNewRide = false;
    _selectedVehicle = null;
    _selectedRideType = null;
    _scheduledDateTime = null;
    _paymentViewModel.resetPayment();

    if (_selectedRideId != null && _activeRides.containsKey(_selectedRideId)) {
      final ride = _activeRides[_selectedRideId]!;
      _currentStep = _stepForRideStatus(ride.status);
      _applyMapStateForSelectedRide();
    } else {
      mapViewModel.clearRoute();
      _ensureOnlineDriversListening();
      _currentStep = HomeStep.initial;
    }
    notifyListeners();
  }

  void _listenForRideStatus(String rideId) {
    // Cancel only this ride's previous listener — other active rides must keep
    // tracking their own status in the background.
    _rideSubscriptions[rideId]?.cancel();
    debugPrint("🎧 Attaching ride listener for rideId: $rideId");

    _rideSubscriptions[rideId] = _rideService.getRideStream(rideId).listen(
      (snapshot) {
        if (!snapshot.exists) {
          debugPrint("❌ Ride document no longer exists — removing ride.");
          _removeActiveRide(rideId);
          return;
        }

        final data = snapshot.data() as Map<String, dynamic>;
        final ride = RideRequest.fromFirestore(snapshot);
        final rawStatus = data['status'] ?? 'pending';
        final status = ride.status;

        debugPrint(
            "🔥 RIDE STATUS ($rideId) → Raw: '$rawStatus' | Enum: ${status.name} | Step: ${_currentStep.name}");

        if (_lastAnnouncedStatusByRide[rideId] != status) {
          _lastAnnouncedStatusByRide[rideId] = status;
          _announceRideStatus(status, data);
        }

        if (status.isTerminal) {
          if (status == RideStatus.cancelled_by_driver) {
            // Keep the listener alive and re-queue the ride so another driver
            // can accept it. Do NOT remove the ride here — that would orphan
            // the pending ride with no one tracking it.
            _cancelledByDriver = true;
            _cancelledByDriverName = data['driverName'] as String?;
            _activeRides[rideId] = ride.copyWith(status: RideStatus.pending);
            if (_selectedRideId == rideId && !_isBookingNewRide) {
              _currentStep = HomeStep.findingDriver;
              _applyMapStateForSelectedRide();
            }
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
          debugPrint("🛑 Terminal status — removing ride $rideId.");
          _removeActiveRide(rideId);
          return;
        }

        _activeRides[rideId] = ride;

        // A ride discovered from the cold-start fallback becomes selectable as
        // soon as its first live snapshot arrives. Never do this while the
        // passenger is deliberately booking another ride.
        if (!_isBookingNewRide &&
            (_selectedRideId == null ||
                !_activeRides.containsKey(_selectedRideId))) {
          _selectedRideId = rideId;
        }

        final isSelected =
            _selectedRideId == rideId && !_isBookingNewRide;

        if (isSelected) {
          final newStep = _stepForRideStatus(status);
          if (newStep != _currentStep) {
            _currentStep = newStep;
            _applyMapStateForSelectedRide();
          }
          // Same-card transitions (e.g. accepted -> enroute -> ongoing) are
          // handled by ActiveTripViewModel on the map.
        }

        _saveActiveRideState();

        if (!_isDisposed) {
          // Safe notify — schedule after current build frame completes.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_isDisposed) notifyListeners();
          });
        }
      },
      onError: (error) {
        debugPrint("❌ Ride listener error ($rideId): $error");
      },
    );
  }

  /// Removes a ride from the active set (cancelled/completed/deleted) and,
  /// if it was the selected one, falls back to another active ride rather
  /// than dropping the passenger to the booking screen while other rides
  /// are still active.
  void _removeActiveRide(String rideId) {
    final wasSelected = _selectedRideId == rideId;
    _activeRides.remove(rideId);
    _rideSubscriptions.remove(rideId)?.cancel();
    _rideRoutes.remove(rideId);
    _lastAnnouncedStatusByRide.remove(rideId);

    if (wasSelected) {
      if (_activeRides.isNotEmpty) {
        _selectedRideId = _activeRides.keys.first;
        if (!_isBookingNewRide) {
          final ride = _activeRides[_selectedRideId]!;
          _currentStep = _stepForRideStatus(ride.status);
          _applyMapStateForSelectedRide();
        }
      } else {
        _selectedRideId = null;
        if (!_isBookingNewRide) {
          _resetToInitialAfterNoRides();
        }
      }
    } else if (_activeRides.isEmpty && !_isBookingNewRide) {
      _selectedRideId = null;
      if (!isBookingFlow) {
        _resetToInitialAfterNoRides();
      }
    }

    _saveActiveRideState();
    if (!_isDisposed) notifyListeners();
  }

  void _resetToInitialAfterNoRides() {
    _selectedRideId = null;
    _isBookingNewRide = false;
    _selectedVehicle = null;
    _selectedRideType = null;
    _scheduledDateTime = null;
    _currentStep = HomeStep.initial;
    _paymentViewModel.resetPayment();
    mapViewModel.clearRoute();
    // Resume showing nearby drivers now that no trip is active.
    _ensureOnlineDriversListening();
    _saveActiveRideState();
    if (!_isDisposed) notifyListeners();
  }

  Future<void> cancelRide() async {
    final rideId = _selectedRideId;
    if (rideId != null) {
      await _rideService.cancelRide(rideId, cancelledBy: 'user');
      _removeActiveRide(rideId);
    }
  }

  Future<void> _checkForActiveRide() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    // Step 1: Ask Firestore for ALL active rides for this user right now.
    List<RideRequest> activeRides = [];
    try {
      activeRides = await _db.getUserActiveRides(uid);
    } catch (error) {
      debugPrint("HomeViewModel: Error loading active rides: $error");
    }

    // Step 2: If Firestore returns nothing, fall back to the saved ride ids.
    // This handles the edge case where the app was killed mid-ride and
    // Firestore hasn't been queried yet.
    if (activeRides.isEmpty) {
      final savedIds = await _loadSavedRideIds();
      debugPrint(
          "🔁 Firestore had no active rides. SharedPrefs fallback: $savedIds");
      if (savedIds.isNotEmpty) {
        for (final id in savedIds) {
          if (!_rideSubscriptions.containsKey(id)) {
            _listenForRideStatus(id);
          }
        }
        _selectedRideId ??= savedIds.first;
        if (!_isBookingNewRide && _currentStep == HomeStep.initial) {
          // Show FindingDriver while we wait for the first listener tick.
          // The listener will correct to activeTrip, scheduledRide, or
          // findingDriver based on the actual Firestore status.
          _currentStep = HomeStep.findingDriver;
          notifyListeners();
        }
        debugPrint("✅ Fallback active ride ids: $savedIds");
        return;
      }

      // No active ride anywhere — make sure we're on the initial screen,
      // unless the passenger is already mid-booking (route/vehicle/payment).
      if (_currentStep == HomeStep.findingDriver ||
          _currentStep == HomeStep.activeTrip ||
          _currentStep == HomeStep.scheduledRide) {
        _resetToInitialAfterNoRides();
      }
      debugPrint("ℹ️ No active ride found.");
      return;
    }

    final previousSelectedId = _selectedRideId;

    // Seed/refresh active rides and attach one doc listener per ride.
    for (final ride in activeRides) {
      _activeRides[ride.id] = ride;
      if (!_rideSubscriptions.containsKey(ride.id)) {
        _listenForRideStatus(ride.id);
      }
    }

    final savedSelectedId = await _loadSavedRideId();
    final savedIds = await _loadSavedRideIds();

    String? target = _selectedRideId;
    if (target == null || !_activeRides.containsKey(target)) {
      if (savedSelectedId != null &&
          _activeRides.containsKey(savedSelectedId)) {
        target = savedSelectedId;
      } else {
        String? match;
        for (final id in savedIds) {
          if (_activeRides.containsKey(id)) {
            match = id;
            break;
          }
        }
        target = match ?? activeRides.first.id;
      }
    }
    _selectedRideId = target;

    await _saveActiveRideState();

    if (!_isBookingNewRide) {
      final selected = _activeRides[_selectedRideId];
      if (selected != null) {
        final newStep = _stepForRideStatus(selected.status);
        final selectionChanged = _selectedRideId != previousSelectedId;
        // Skip resetting the map overlays when resuming on the same ride and
        // card — clears/restores would momentarily drop the driver marker
        // that ActiveTripViewModel is already updating.
        if (selectionChanged || newStep != _currentStep) {
          _currentStep = newStep;
          _applyMapStateForSelectedRide();
        }
      }
    }

    debugPrint("✅ Active rides found: ${activeRides.map((r) => r.id).toList()}");
    notifyListeners();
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
    for (final sub in _rideSubscriptions.values) {
      sub.cancel();
    }
    _rideSubscriptions.clear();
    _activeRides.clear();
    _rideRoutes.clear();
    _lastAnnouncedStatusByRide.clear();
    _selectedRideId = null;
    _isBookingNewRide = false;

    await _saveActiveRideState();

    _userProfile = null;
    _savedPlaces = [];
    _recentDestinations = [];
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
    for (final sub in _rideSubscriptions.values) {
      sub.cancel();
    }
    _rideSubscriptions.clear();
    _paymentViewModel.removeListener(_onPaymentStateChanged);
    super.dispose();
  }
}
