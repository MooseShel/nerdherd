import 'dart:async';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import '../models/study_spot.dart';
import '../models/user_profile.dart';
import '../services/map_service.dart';
import 'auth_provider.dart';

part 'map_provider.g.dart';

// 1. Map Service Provider
@Riverpod(keepAlive: true)
MapService mapService(Ref ref) {
  final supabase = ref.watch(supabaseClientProvider);
  return MapService(supabase);
}

// 2. User Location Provider (Stream)
@Riverpod(keepAlive: true)
Stream<LatLng> userLocation(Ref ref) async* {
  bool serviceEnabled;
  LocationPermission permission;

  // Test if location services are enabled.
  serviceEnabled = await Geolocator.isLocationServiceEnabled();
  if (!serviceEnabled) {
    // Location services are not enabled don't continue
    // accessing the position and request users of the
    // App to enable the location services.
    return;
  }

  permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    // DO NOT Request permission here. Let the UI layer (MapPage) handle it.
    // Just yield nothing or return.
    return;
  }

  if (permission == LocationPermission.deniedForever) {
    // Permissions are denied forever, handle appropriately.
    return;
  }

  // When we reach here, permissions are granted and we can
  // continue accessing the position of the device.
  yield* Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 10,
    ),
  ).map((p) => LatLng(p.latitude, p.longitude));
}

// 3. Study Spots Provider
@Riverpod(keepAlive: true)
class StudySpots extends _$StudySpots {
  @override
  FutureOr<List<StudySpot>> build() async {
    // Initial empty state or fetch nearby defaults?
    // We'll wait for manual search triggers or location updates.
    return [];
  }

  Future<void> search(LatLng center, {double radius = 2000}) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      final service = ref.read(mapServiceProvider);
      return service.fetchStudySpots(center, radius: radius);
    });
  }
}

// 4. Peers Provider
// 4. Blocked Users Provider
@Riverpod(keepAlive: true)
class BlockedUsers extends _$BlockedUsers {
  @override
  Future<Set<String>> build() async {
    final service = ref.watch(mapServiceProvider);
    return service.getBlockedUserIds();
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      final service = ref.read(mapServiceProvider);
      return service.getBlockedUserIds();
    });
  }
}

// 5. Peers Provider
// Fetches only nearby, recently active users via the get_nearby_peers RPC
// (previously the whole profiles table was streamed to every client).
// Refreshes when the search center changes and every [_refreshInterval].
@Riverpod(keepAlive: true)
class Peers extends _$Peers {
  static const _refreshInterval = Duration(seconds: 30);
  LatLng? _center;
  Timer? _timer;
  bool _inFlight = false;

  @override
  Future<List<UserProfile>> build() async {
    // Rebuild (and re-filter) when the block list changes.
    ref.watch(blockedUsersProvider);
    _timer?.cancel();
    _timer = Timer.periodic(_refreshInterval, (_) => _refresh());
    ref.onDispose(() => _timer?.cancel());
    final center = _center;
    if (center == null) return [];
    return _fetch(center);
  }

  /// Set the point to search around (user location or "search this area").
  Future<void> setCenter(LatLng center) async {
    _center = center;
    await _refresh(force: true);
  }

  Future<void> _refresh({bool force = false}) async {
    final center = _center;
    if (center == null || (_inFlight && !force)) return;
    try {
      final peers = await _fetch(center);
      state = AsyncValue.data(peers);
    } catch (e, st) {
      // Keep showing the last good result on transient network errors.
      if (!state.hasValue) state = AsyncValue.error(e, st);
    }
  }

  Future<List<UserProfile>> _fetch(LatLng center) async {
    _inFlight = true;
    try {
      final service = ref.read(mapServiceProvider);
      final blockedIds =
          ref.read(blockedUsersProvider).value ?? const <String>{};
      final peers = await service.fetchNearbyPeers(center);
      return peers.where((u) => !blockedIds.contains(u.userId)).toList();
    } finally {
      _inFlight = false;
    }
  }
}
