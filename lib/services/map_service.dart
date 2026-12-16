import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geolocator/geolocator.dart';
import '../models/study_spot.dart';
import '../models/user_profile.dart';
import 'logger_service.dart';

class MapService {
  final SupabaseClient _supabase;

  MapService(this._supabase);

  // 1. Fetch Study Spots
  Future<List<StudySpot>> fetchStudySpots(LatLng center,
      {double radius = 2000}) async {
    try {
      // 1. Load Verified Spots (Database) - Fast
      // Note: For large DBs, use PostGIS. Here we fetch and filter locally for simulation.
      final verifiedData = await _supabase.from('study_spots').select();
      final allVerified =
          (verifiedData as List).map((e) => StudySpot.fromJson(e)).toList();

      // Filter verified spots by distance
      final verifiedSpots = allVerified.where((spot) {
        final dist = Geolocator.distanceBetween(
          center.latitude,
          center.longitude,
          spot.latitude,
          spot.longitude,
        );
        return dist <= radius;
      }).toList();

      return verifiedSpots;
    } catch (e) {
      logger.error("Error fetching study spots", error: e);
      return [];
    }
  }

  // 2. Nearby peers (server-side radius + recency filter, public columns only)
  Future<List<UserProfile>> fetchNearbyPeers(LatLng center,
      {int radiusMeters = 20000, int limit = 200}) async {
    final rows = await _supabase.rpc('get_nearby_peers', params: {
      'p_lat': center.latitude,
      'p_long': center.longitude,
      'p_radius_m': radiusMeters,
      'p_limit': limit,
    });
    return (rows as List)
        .map((e) => UserProfile.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // 3. Update Location
  Future<void> updateLocation(String userId, double lat, double long) async {
    try {
      await _supabase.from('profiles').upsert({
        'user_id': userId,
        'lat': lat,
        'long': long,
        'last_updated': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      logger.error("❌ MapService: Upsert failed", error: e);
      rethrow;
    }
  }

  // 4. Go Ghost (Clear Location)
  Future<void> goGhost(String userId) async {
    try {
      logger.debug("👻 Going Ghost: Clearing location from DB...");
      await _supabase.from('profiles').update({
        'lat': null,
        'long': null,
        'last_updated': DateTime.now().toIso8601String(),
      }).eq('user_id', userId);
    } catch (e) {
      logger.error("Failed to go ghost", error: e);
      rethrow;
    }
  }

  Future<Set<String>> getBlockedUserIds() async {
    final myId = _supabase.auth.currentUser?.id;
    if (myId == null) return {};

    try {
      final response = await _supabase
          .from('blocked_users')
          .select('blocked_id')
          .eq('blocker_id', myId);

      return (response as List).map((e) => e['blocked_id'] as String).toSet();
    } catch (e) {
      logger.error("Error fetching blocked users", error: e);
      return {};
    }
  }
}
