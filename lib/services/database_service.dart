
import 'package:cloud_firestore/cloud_firestore.dart';

import '../app/enums.dart';
import '../models/driver_profile.dart';
import '../models/ride_request_model.dart';
import '../models/saved_places.dart';
import '../models/user_profile.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class DatabaseService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  Future<void> createUserProfile({
    required String uid,
    required String firstName,
    required String lastName,
    required String email,
    required String phone,
    String dateOfBirth = '',
    String gender = '',
  }) async {
    try {
      await _db.collection('users').doc(uid).set({
        'firstName': firstName,
        'lastName': lastName,
        'email': email,
        'phone': phone,
        'role': UserRole.user.name,
        'profileImageUrl': '',
        'isBlocked': false,
        'rating': 5.0,
        'pushNotificationsEnabled': true,
        'dateOfBirth': dateOfBirth,
        'gender': gender,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      rethrow;
    }
  }

  Future<void> createDriverProfile({
    required String uid,
    required String firstName,
    required String lastName,
    required String email,
    required String phone,
    required String licenseUrl,
    String dateOfBirth = '',
    String gender = '',
    String bankAccountName = '',
    String bankName = '',
    String accountNumber = '',
    String bankCode = '',
  }) async {
    try {
      await _db.collection('users').doc(uid).set({
        'firstName': firstName,
        'lastName': lastName,
        'email': email,
        'phone': phone,
        'licenseUrl': licenseUrl,
        'role': UserRole.driver.name,
        'profileImageUrl': '',
        'isApproved': false,
        'isOnline': false,
        'isBlocked': false,
        'rating': 5.0,
        'pushNotificationsEnabled': true,
        'dateOfBirth': dateOfBirth,
        'gender': gender,
        'bankAccountName': bankAccountName,
        'bankName': bankName,
        'accountNumber': accountNumber,
        'bankCode': bankCode,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      rethrow;
    }
  }

  Future<bool> profileExists(String uid) async {
    final doc = await _db.collection('users').doc(uid).get();
    return doc.exists;
  }

  Future<UserProfile> getUserProfile(String uid) async {
    try {
      final doc = await _db.collection('users').doc(uid).get();
      if (doc.exists) {
        return UserProfile.fromFirestore(doc);
      } else {
        throw Exception("User profile not found!");
      }
    } catch (e) {
      rethrow;
    }
  }

  Future<DriverProfile> getDriverProfile(String uid) async {
    try {
      final doc = await _db.collection('users').doc(uid).get();
      if (doc.exists) {
        return DriverProfile.fromFirestore(doc);
      } else {
        throw Exception("Driver profile not found!");
      }
    } catch (e) {
      rethrow;
    }
  }


  Future<void> updateDriverOnlineStatus(String uid, bool isOnline) async {
    try {
      final Map<String, dynamic> updateData = {'isOnline': isOnline};

      if (isOnline) {
        updateData['lastWentOnlineAt'] = FieldValue.serverTimestamp();
      }
      await _db.collection('users').doc(uid).update(updateData);
    } catch (e) {
      rethrow;
    }
  }


  Stream<DocumentSnapshot> getDriverLocationStream(String driverId) {
    return _db.collection('drivers').doc(driverId).snapshots();
  }

  Stream<LatLng> getDriverLatLngStream(String? driverId) {
    return getDriverLocationStream(driverId!).map((DocumentSnapshot snapshot) {
      if (!snapshot.exists) {
        throw Exception('Driver location document not found');
      }
      final data = snapshot.data() as Map<String, dynamic>? ?? {};
      final lat = (data["latitude"] as num?)?.toDouble();
      final lng = (data["longitude"] as num?)?.toDouble();
      if (lat == null || lng == null) {
        throw Exception('Location field missing in driver document');
      }
      return LatLng(lat, lng);
    });
  }

  Stream<List<DocumentSnapshot>> getTodaysTripsStream(String driverId) {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);

    // Only filter on driverId in Firestore (single-field query — no composite
    // index required). Status and date are filtered client-side so today's
    // earnings work immediately without creating a Firestore index.
    return _db
        .collection('rideRequests')
        .where('driverId', isEqualTo: driverId)
        .snapshots()
        .map((snapshot) => snapshot.docs.where((doc) {
              final data = doc.data() as Map<String, dynamic>?;
              if (data == null) return false;
              final status = data['status'];
              if (status != 'completed' && status != 'cancelled') return false;
              final createdAt = data['createdAt'];
              if (createdAt is Timestamp) {
                return !createdAt.toDate().isBefore(startOfDay);
              }
              return true;
            }).toList());
  }

  Future<void> updateUserProfileData(String uid, Map<String, dynamic> data) async {
    try {
      await _db.collection('users').doc(uid).update(data);
    } catch (e) {
      rethrow;
    }
  }

  Future<void> deleteUserProfile(String uid) async {
    try {
      await _db.collection('users').doc(uid).delete();
    } catch (e) {
      rethrow;
    }
  }

  Future<List<SavedPlace>> getSavedPlaces(String uid) async {
    try {
      // FIX: Used _db.collection('users') directly instead of undefined variable.
      final snapshot = await _db.collection('users').doc(uid).collection('savedPlaces').get();
      return snapshot.docs.map((doc) => SavedPlace.fromMap(doc.id, doc.data())).toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> addOrUpdateSavedPlace(String uid, SavedPlace place) async {
    try {
      // FIX: Used _db.collection('users') directly.
      await _db.collection('users').doc(uid).collection('savedPlaces').doc(place.name).set(place.toMap());
    } catch (e) {
      rethrow;
    }
  }

  Future<void> deleteSavedPlace(String uid, String placeName) async {
    try {
      // FIX: Used _db.collection('users') directly.
      await _db.collection('users').doc(uid).collection('savedPlaces').doc(placeName).delete();
    } catch (e) {
      rethrow;
    }
  }

  Future<List<RideDestination>> getRecentDestinations(String uid) async {
    try {
      // Query the 10 most recent completed rides for the user
      final snapshot = await _db
          .collection('rideRequests')
          .where('userId', isEqualTo: uid)
          .where('status', isEqualTo: RideStatus.completed.name)
          .orderBy('createdAt', descending: true)
          .limit(10)
          .get();

      if (snapshot.docs.isEmpty) {
        return [];
      }

      final rideRequests = snapshot.docs
          .map((doc) => RideRequest.fromFirestore(doc)) // Use your RideRequest model's factory
          .toList();

      // Use a Map to get unique destinations based on address, keeping the most recent
      final Map<String, RideDestination> uniqueDestinations = {};
      for (var ride in rideRequests) {
        // This ensures we only add each address once
        if (!uniqueDestinations.containsKey(ride.destinationAddress)) {
          uniqueDestinations[ride.destinationAddress] = RideDestination(address: ride.destinationAddress,
              latitude: ride.destinationLocation.latitude, longitude: ride.destinationLocation.longitude)
          ;
        }
      }

      // Return the unique destinations, up to a max of 3 for the UI
      return uniqueDestinations.values.take(3).toList();

    } catch (e) {
      return [];
    }
  }

  Future<String?> createRideRequest(RideRequest rideRequest) async {
    try {
      final docRef = await _db.collection('rideRequests').add(rideRequest.toMap());
      return docRef.id; // Return the ID of the new ride document
    } catch (e) {
      rethrow;
    }
  }

  Future<List<RideRequest>> getUpcomingRides(String uid) async {
    try {
      final snapshot = await _db
          .collection('rideRequests')
          .where('userId', isEqualTo: uid)
          .where('status', whereIn: [
            'pending',
            'accepted',
            'enroute',
            'ongoing',
            'scheduled',
          ])
          .orderBy('createdAt', descending: true)
          .get();

      return snapshot.docs.map((doc) => RideRequest.fromFirestore(doc)).toList();
    } catch (e) {
      return [];
    }
  }

  Stream<List<RideRequest>> getUpcomingRidesStream(String uid) {
    return _db
        .collection('rideRequests')
        .where('userId', isEqualTo: uid)
        .where('status', whereIn: [
          'pending',
          'accepted',
          'enroute',
          'ongoing',
          'scheduled',
        ])
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map((snap) => snap.docs.map((d) => RideRequest.fromFirestore(d)).toList());
  }

  /// All active/scheduled rides for a passenger. A passenger can have
  /// multiple concurrent rides (and switch between them in the UI).
  Future<List<RideRequest>> getUserActiveRides(String uid) async {
    try {
      final snapshot = await _db
          .collection('rideRequests')
          .where('userId', isEqualTo: uid)
          .where('status', whereIn: [
            'pending',
            'accepted',
            'enroute',
            'ongoing',
            'scheduled',
          ])
          .orderBy('createdAt', descending: true)
          .get();

      return snapshot.docs
          .map((doc) => RideRequest.fromFirestore(doc))
          .toList();
    } catch (e) {
      return [];
    }
  }

  // Every RideStatus that RideStatusX.isTerminal recognizes — keep in sync
  // with that extension. 'cancelled_by_driver' and 'failed' were previously
  // missing here, so a ride ending in either state fell out of the upcoming
  // query (no longer pending/accepted/enroute/ongoing) without ever
  // qualifying for this one either: it just vanished from Activity instead
  // of moving into Past Rides.
  static const _terminalRideStatuses = [
    'completed',
    'cancelled',
    'cancelled_by_driver',
    'failed',
  ];

  Future<List<RideRequest>> getPastRides(String uid) async {
    try {
      final snapshot = await _db
          .collection('rideRequests')
          .where('userId', isEqualTo: uid)
          .where('status', whereIn: _terminalRideStatuses)
          .orderBy('createdAt', descending: true)
          .limit(20) // Limit to the last 20 past rides for performance
          .get();

      return snapshot.docs.map((doc) => RideRequest.fromFirestore(doc)).toList();
    } catch (e) {
      return [];
    }
  }

  Stream<List<RideRequest>> getPastRidesStream(String uid) {
    return _db
        .collection('rideRequests')
        .where('userId', isEqualTo: uid)
        .where('status', whereIn: _terminalRideStatuses)
        .orderBy('createdAt', descending: true)
        .limit(20)
        .snapshots()
        .map((snap) => snap.docs.map((d) => RideRequest.fromFirestore(d)).toList());
  }

  Future<String?> getCurrentRide(String uid) async {
    try {
      final query = _db
          .collection('rideRequests')
          .where('driverId', isEqualTo: uid)
          .where('status', whereIn: ['pending', 'accepted', 'enroute', 'ongoing'])
          .orderBy('createdAt', descending: true)
          .limit(1);

      final snapshot = await query.get();

      if (snapshot.docs.isNotEmpty) {
        return RideRequest.fromFirestore(snapshot.docs.first).id;
      }

      return null;
    } catch (e) {
      return null;
    }
  }

  Future<String?> getUserCurrentRide(String uid) async {
    try {
      final query = _db
          .collection('rideRequests')
          .where('userId', isEqualTo: uid)
          .where('status', whereIn: ['pending', 'accepted', 'enroute', 'ongoing','scheduled'])
          .orderBy('createdAt', descending: true)
          .limit(1);

      final snapshot = await query.get();

      if (snapshot.docs.isNotEmpty) {
        final ride = RideRequest.fromFirestore(snapshot.docs.first);
        return ride.id;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Stream<QuerySnapshot> getOnlineDriversStream() {
    return _db.collection('drivers').where('isOnline', isEqualTo: true).snapshots();
  }
}