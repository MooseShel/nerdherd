// ignore: unused_import

import 'dart:ui' as ui; // For ImageFilter and Canvas
import 'dart:async';
import 'dart:convert';
// import 'dart:typed_data'; // Unnecessary
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart'; // Add this
import 'models/user_profile.dart';
import 'widgets/glass_profile_drawer.dart';
import 'profile_page.dart';
import 'chat_page.dart';
import 'services/logger_service.dart';
import 'services/haptic_service.dart';
import 'package:flutter/foundation.dart'; // For kIsWeb

import 'widgets/map_filter_widget.dart';
import 'notifications_page.dart';
import 'conversations_page.dart'; // NEW
import 'models/study_spot.dart'; // NEW
import 'providers/user_profile_provider.dart'; // NEW
import 'widgets/study_spot_details_sheet.dart'; // NEW
import 'pages/serendipity/struggle_status_widget.dart'; // Serendipity Engine
import 'services/matching_service.dart';
import 'config/theme.dart';
import 'models/serendipity_match.dart';
import 'pages/serendipity/match_intro_sheet.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nerd_herd/providers/map_provider.dart';
import 'providers/ghost_mode_provider.dart';
import 'providers/chat_provider.dart';
import 'providers/serendipity_provider.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

// Services

class MapPage extends ConsumerStatefulWidget {
  const MapPage({super.key});

  @override
  ConsumerState<MapPage> createState() => _MapPageState();
}

class _MapPageState extends ConsumerState<MapPage> {
  Timer? _heartbeatTimer;
  MapLibreMapController? mapController;
  final supabase = Supabase.instance.client;

  // Ah, lines 188 uses `placesService`. It is likely a global or imported from `services/places_service.dart`.
  // Wait, `places_service.dart` usually exposes a singleton or simple class.
  // Let's assume we can create it.

  // bool _botsSpawned = false; // REMOVED

  // Getter for Study Mode (Visible) derived from Ghost Mode (Invisible)
  // Default to true (Visible) if loading, to ensure we broadcast if we have location.
  // If we turn out to be Ghost, the listener will correct it immediately.
  bool get _isStudyMode => !(ref.read(ghostModeProvider).value ?? false);

  Map<String, UserProfile> _peers = {};
  StreamSubscription? _requestsSubscription;
  LatLng? _currentLocation;

  final Set<String> _seenRequests = {}; // Track shown requests
  MapFilters _filters = MapFilters();
  bool _isFilterExpanded = false; // NEW: Controlled state for filter

  // Optimization: Reactive Broadcast State
  LatLng? _lastBroadcastLocation;
  DateTime? _lastBroadcastTime;
  int _unreadSystemCount = 0; // Unread system notifications
  bool _isUpdatingMarkers = false;
  RealtimeChannel? _notificationsChannel;
  // RealtimeChannel? _messagesChannel; // REPLACED BY RIVERPOD
  RealtimeChannel? _presenceChannel;
  Set<String> _onlineUserIds = {};

  // Map Styles
  static const String _darkMapStyle =
      "https://basemaps.cartocdn.com/gl/dark-matter-gl-style/style.json";
  static const String _lightMapStyle =
      "https://basemaps.cartocdn.com/gl/positron-gl-style/style.json";

  CameraPosition? _initialPosition;

  // Search Area Logic
  bool _isFetchingSpots = false;
  bool _showSearchThisArea = false;
  LatLng? _lastFetchLocation;
  LatLng? _cameraTarget; // Track camera center
  bool _initialSpotsFetched = false; // Simulation: auto-fetch on login

  @override
  void initState() {
    super.initState();
    // Initialize Services - REMOVED (Handled by Riverpod)
    // _placesService = ...
    // _mapService = ...

    // _mapService = ...

    // _loadSettings(); // REMOVED: Managed by ghostModeProvider
    // Heartbeat: Force location update every 2 minutes to keep "last_updated" fresh
    _heartbeatTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      if (_currentLocation != null && _isStudyMode) {
        _broadcastLocationThrottle(_currentLocation!, force: true);
      }
    });

    _loadInitialLocation(); // Fast load

    _checkLocationPermissions();
    // _startLocationUpdates(); // REMOVED (Riverpod)
    // ... rest of init
    // _subscribeToPeers(); // REMOVED (Riverpod)
    _subscribeToRequests();
    _subscribeToNotifications();
    // _subscribeToMessages(); // REPLACED BY RIVERPOD
    _setupPresence();
    // _fetchStudySpots(); // REMOVED (Riverpod controls)
    _checkForAnnouncements();
  }

  Future<void> _checkForAnnouncements() async {
    try {
      final response = await supabase
          .from('announcements')
          .select()
          .eq('is_active', true)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      if (response != null && mounted) {
        // Show banner
        ScaffoldMessenger.of(context).showMaterialBanner(
          MaterialBanner(
            content: Text(
              '📢 ${response['title']}: ${response['message']}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Colors.amberAccent,
            actions: [
              TextButton(
                onPressed: () {
                  ScaffoldMessenger.of(context).hideCurrentMaterialBanner();
                },
                child: const Text('DISMISS'),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      // sticky error ignored for announcements
    }
  }

  Future<void> _loadInitialLocation() async {
    try {
      // getLastKnownPosition is not supported on Web
      // We skip this check on web to avoid the PlatformException
      Position? position;
      if (!kIsWeb) {
        position = await Geolocator.getLastKnownPosition();
      }

      if (position != null) {
        if (!mounted) return;
        setState(() {
          _initialPosition = CameraPosition(
            target: LatLng(position!.latitude, position.longitude),
            zoom: 15,
          );
        });
      } else {
        // Fallback to NYC if absolutely no location found
        setState(() {
          _initialPosition = const CameraPosition(
            target: LatLng(40.7128, -74.0060),
            zoom: 14,
          );
        });
      }
    } catch (e) {
      setState(() {
        _initialPosition = const CameraPosition(
          target: LatLng(40.7128, -74.0060),
          zoom: 14,
        );
      });
    }
  }

  // final SimulationService _simulationService = SimulationService(); // REMOVED
  List<StudySpot> _studySpots = []; // NEW
  // Map<String, UserProfile> _simulatedPeers = {}; // REMOVED

  Future<void> _fetchStudySpots(
      {bool userTriggered = false, double radius = 20000}) async {
    if (_isFetchingSpots) return;

    // Determine target location: Camera Center (if manual) or Current Location (auto)
    final LatLng? target = userTriggered ? _cameraTarget : _currentLocation;
    if (target == null) return;

    setState(() {
      _isFetchingSpots = true;
      if (userTriggered) _showSearchThisArea = false;
    });

    try {
      // Use Provider
      await Future.wait([
        ref.read(studySpotsProvider.notifier).search(target, radius: radius),
        ref.read(peersProvider.notifier).setCenter(target),
      ]);

      // Local state update handled by ref.listen in build()
      if (mounted) {
        setState(() {
          _lastFetchLocation = target;
          _isFetchingSpots = false;
        });
      }

      _updateMapMarkers(); // Trigger redraw
    } catch (e) {
      logger.error("Error fetching study spots", error: e);
      if (mounted) setState(() => _isFetchingSpots = false);
    }
  }

  void _onCameraMove(CameraPosition position) {
    _cameraTarget = position.target;
  }

  void _onCameraIdle() {
    if (_lastFetchLocation == null || _cameraTarget == null) return;

    // Calculate distance from last fetch
    final dist = Geolocator.distanceBetween(
      _lastFetchLocation!.latitude,
      _lastFetchLocation!.longitude,
      _cameraTarget!.latitude,
      _cameraTarget!.longitude,
    );

    // If moved > 1km, show "Search Area" button
    if (dist > 1000) {
      if (!_showSearchThisArea) {
        setState(() => _showSearchThisArea = true);
      }
    }
  }

  // Pre-load market icons
  Future<void> _loadCustomMarkers() async {
    if (mapController == null) return;

    final markers = {
      'marker_student': (Icons.school, const Color(0xFF00E676)), // Green
      'marker_tutor': (
        Icons.workspace_premium,
        const Color(0xFFD500F9)
      ), // Purple
      'marker_cafe': (Icons.coffee, const Color(0xFF546E7A)), // Charcoal
      'marker_library': (
        Icons.library_books,
        const Color(0xFF5C6BC0)
      ), // Indigo
      'marker_restaurant': (Icons.restaurant, const Color(0xFFEF5350)), // Red
      'marker_other_spot': (Icons.place, const Color(0xFF78909C)), // Blue Grey
      'marker_sponsored': (Icons.auto_awesome, const Color(0xFFFFD600)), // Gold
      'marker_me': (
        Icons.person_pin,
        const Color(0xFF00E5FF)
      ), // Cyan (distinct from green students)
    };

    for (var entry in markers.entries) {
      try {
        final bytes = await _createMarkerImage(entry.value.$1, entry.value.$2);
        await mapController!.addImage(entry.key, bytes);
        logger.debug("✅ Registered marker: ${entry.key}");
      } catch (e) {
        logger.error("❌ Failed to register marker: ${entry.key}", error: e);
      }
    }
  }

  // Helper for responsive marker scale
  double _getMarkerScale() {
    // Target Sizes:
    // Web: ~50px (Standard cursor interaction) -> 350 * 0.14
    // Mobile: ~90px (Finger accessible) -> 350 * 0.26
    // Base Resolution: 350px
    if (kIsWeb) {
      return 0.14;
    } else {
      return 0.26;
    }
  }

  Future<Uint8List> _createMarkerImage(IconData icon, Color? color) async {
    final pictureRecorder = ui.PictureRecorder();
    final canvas = Canvas(pictureRecorder);

    // INCREASED RESOLUTION: 250 -> 350 for crispness on high DPI screens (Retina/OLED)
    const size = 350.0;

    // Proportional padding/sizing
    const padding = size * 0.1; // 10% padding (25px)
    const innerSize = size - (padding * 2);

    // DEFENSIVE: Fallback if color is theoretically null (fixes reported crash)
    final safeColor = color ?? Colors.white;

    // 1. Draw Background (Matte Frosted Circle)
    final paint = Paint()
      ..color =
          safeColor.withValues(alpha: 0.9) // Higher opacity for matte look
      ..style = PaintingStyle.fill;

    // Subtle shadow for 3D effect (diffused)
    // Scaled blur and offset for larger size
    canvas.drawCircle(
      const Offset(size / 2, size / 2 + 5), // +5 offset
      innerSize / 2,
      Paint()
        ..color = Colors.blue.withValues(alpha: 0.3)
        ..maskFilter =
            const ui.MaskFilter.blur(BlurStyle.normal, 10), // 10 blur
    );

    canvas.drawCircle(const Offset(size / 2, size / 2), innerSize / 2, paint);

    // 2. Draw Matte Border (Semi-transparent white)
    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = size * 0.04; // 4% stroke (10px)
    canvas.drawCircle(
        const Offset(size / 2, size / 2), innerSize / 2, borderPaint);

    // 3. Draw Icon
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    textPainter.text = TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontSize: innerSize * 0.55,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: Colors.white,
      ),
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(
          size / 2 - textPainter.width / 2, size / 2 - textPainter.height / 2),
    );

    final image = await pictureRecorder
        .endRecording()
        .toImage(size.toInt(), size.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  }

  // Helper for verified vs general styling
  SymbolOptions _getSpotSymbolStyle(StudySpot spot) {
    String iconImage = 'marker_other_spot';

    if (spot.isSponsored) {
      iconImage = 'marker_sponsored';
    } else {
      switch (spot.type.toLowerCase()) {
        case 'cafe':
          iconImage = 'marker_cafe';
          break;
        case 'library':
          iconImage = 'marker_library';
          break;
        case 'restaurant':
        case 'bar':
          iconImage = 'marker_restaurant';
          break;
      }
    }

    return SymbolOptions(
      geometry: LatLng(spot.latitude, spot.longitude),
      iconImage: iconImage,
      iconSize: _getMarkerScale(), // USE DYNAMIC SCALE
      iconOpacity: 1.0,
      zIndex: 5, // Explicit zIndex to ensure valid number for sorting
    );
  }

  Future<int> _fetchUnreadSystemCount(String userId) {
    // SYSTEM notifications only (excluding chat messages)
    return supabase
        .from('notifications')
        .count(CountOption.exact)
        .eq('user_id', userId)
        .eq('read', false)
        .neq('type', 'message')
        .neq('type', 'chat_message');
  }

  Future<void> _subscribeToNotifications() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    // Initial fetch for SYSTEM notifications (excluding messages)
    try {
      final count = await _fetchUnreadSystemCount(user.id);
      if (mounted) setState(() => _unreadSystemCount = count);
    } catch (e, st) {
      logger.error('Error fetching unread notification count',
          error: e, stackTrace: st);
    }

    if (!mounted) return;

    // Avoid stacking duplicate channels when re-subscribing
    // (e.g. after returning from NotificationsPage).
    final previous = _notificationsChannel;
    if (previous != null) {
      _notificationsChannel = null;
      try {
        await supabase.removeChannel(previous);
      } catch (e, st) {
        logger.warning('Error removing notifications channel',
            error: e, stackTrace: st);
      }
      if (!mounted) return;
    }

    // Listen
    try {
      _notificationsChannel = supabase
          .channel('public:notifications:${user.id}')
          .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'notifications',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'user_id',
                value: user.id,
              ),
              callback: (payload) async {
                try {
                  final newRecord = payload.newRecord;

                  // SENDER FEEDBACK: Someone is interested in their SOS
                  if (newRecord['type'] == 'buddy_interested' && mounted) {
                    final matchId = newRecord['data']?['match_id'];
                    final interestedId = newRecord['data']?['interested_id'];
                    if (matchId != null && interestedId != null) {
                      _showBuddyInterestedModal(matchId, interestedId);
                    }
                  }

                  // RECEIVER FEEDBACK: Match finalized by sender
                  if (newRecord['type'] == 'match_confirmed' && mounted) {
                    final matchId = newRecord['data']?['match_id'];
                    final confirmerId = newRecord['data']?['confirmer_id'];
                    if (matchId != null && confirmerId != null) {
                      _showMatchConfirmedModal(matchId, confirmerId);
                    }
                  }

                  // Refresh count on any change
                  final newCount = await _fetchUnreadSystemCount(user.id);
                  if (mounted) setState(() => _unreadSystemCount = newCount);
                } catch (e, st) {
                  logger.error('Error handling notification event',
                      error: e, stackTrace: st);
                }
              })
          .subscribe();
    } catch (e, st) {
      logger.error('Error subscribing to notifications',
          error: e, stackTrace: st);
    }
  }

  void _showBuddyInterestedModal(String matchId, String otherUserId) async {
    try {
      final profileData = await supabase
          .from('public_profiles')
          .select()
          .eq('user_id', otherUserId)
          .maybeSingle();

      if (profileData != null && mounted) {
        final profile = UserProfile.fromJson(profileData);

        showDialog(
          context: context,
          builder: (context) => PointerInterceptor(
            child: AlertDialog(
              backgroundColor:
                  Theme.of(context).cardColor.withValues(alpha: 0.95),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: const Text('Buddy Interested! 🤩',
                  textAlign: TextAlign.center),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 40,
                    backgroundImage: profile.avatarUrl != null &&
                            profile.avatarUrl!.isNotEmpty
                        ? (profile.avatarUrl!.startsWith('assets/')
                            ? AssetImage(profile.avatarUrl!) as ImageProvider
                            : CachedNetworkImageProvider(profile.avatarUrl!))
                        : null,
                    child: profile.avatarUrl == null
                        ? const Icon(Icons.person, size: 40)
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Text(
                      '${profile.fullName ?? "A buddy"} wants to study with you!',
                      textAlign: TextAlign.center),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Later'),
                ),
                ElevatedButton(
                  onPressed: () {
                    Navigator.pop(context);
                    // Open the match sheet for confirmation
                    _showMatchIntroSheetById(matchId);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.serendipityOrange,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Review & Confirm'),
                ),
              ],
            ),
          ),
        );
      }
    } catch (e) {
      logger.error("Error showing buddy interested modal", error: e);
    }
  }

  void _showMatchConfirmedModal(String matchId, String otherUserId) async {
    try {
      final profileData = await supabase
          .from('public_profiles')
          .select()
          .eq('user_id', otherUserId)
          .maybeSingle();

      if (profileData != null && mounted) {
        final profile = UserProfile.fromJson(profileData);

        showDialog(
          context: context,
          builder: (context) => PointerInterceptor(
            child: AlertDialog(
              backgroundColor:
                  Theme.of(context).cardColor.withValues(alpha: 0.95),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: const Text('Match Confirmed! 🎉',
                  textAlign: TextAlign.center),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 40,
                    backgroundImage: profile.avatarUrl != null &&
                            profile.avatarUrl!.isNotEmpty
                        ? (profile.avatarUrl!.startsWith('assets/')
                            ? AssetImage(profile.avatarUrl!) as ImageProvider
                            : CachedNetworkImageProvider(profile.avatarUrl!))
                        : null,
                    child: profile.avatarUrl == null
                        ? const Icon(Icons.person, size: 40)
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Text(
                      '${profile.fullName ?? "Your buddy"} is ready! Handshake complete.',
                      textAlign: TextAlign.center),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Later'),
                ),
                ElevatedButton(
                  onPressed: () {
                    Navigator.pop(context);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                          builder: (_) => ChatPage(otherUser: profile)),
                    );
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Start Chatting'),
                ),
              ],
            ),
          ),
        );
      }
    } catch (e) {
      logger.error("Error showing match confirmed modal", error: e);
    }
  }

  void _showMatchIntroSheetById(String matchId) async {
    try {
      final matchData = await supabase
          .from('serendipity_matches')
          .select()
          .eq('id', matchId)
          .single();

      if (mounted) {
        final match = SerendipityMatch.fromJson(matchData);
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (context) => PointerInterceptor(
            child: MatchIntroSheet(match: match),
          ),
        );
      }
    } catch (e) {
      logger.error("Error showing match intro sheet from ID", error: e);
    }
  }

  // _subscribeToMessages REMOVED - using totalUnreadMessagesProvider

  // SupabaseClient? _botClient; // UNUSED since switching to local bots

  @override
  void dispose() {
    // _peersSubscription?.cancel(); // Riverpod handles this
    _requestsSubscription?.cancel();
    // _locationSubscription?.cancel(); // Riverpod handles this
    _notificationsChannel?.unsubscribe();
    // _messagesChannel?.unsubscribe();
    _presenceChannel?.unsubscribe();
    _heartbeatTimer?.cancel();

    super.dispose();
  }

  // Credentials (re-declared for simulation client usage)
  // Credentials (re-declared for simulation client usage)
  // static const _supabaseUrl = 'https://zzdasdmceaykwjsozums.supabase.co'; // UNUSED
  // static const _supabaseKey =
  //    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...'; // UNUSED

  void _updateOwnLocation(LatLng pos) {
    if (!mounted) return;
    if (_currentLocation != pos) {
      // No setState: nothing in build() depends on this field, so a location
      // fix must not rebuild the whole map page. Markers are updated in place
      // (only the "me" marker moves); the SOS widget listens on its own.
      _currentLocation = pos;
      _updateMapMarkers();

      // Initial Fetch: Auto-fetch spots on first valid location
      if (!_initialSpotsFetched && mounted) {
        _initialSpotsFetched = true;
        _fetchStudySpots(radius: 20000);
      }

      // Reactive Broadcast
      if (_isStudyMode) {
        _broadcastLocationThrottle(pos);
      }
    }
  }

  // Simulation methods removed

  Future<void> _broadcastLocationThrottle(LatLng pos,
      {bool force = false}) async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final now = DateTime.now();
    bool shouldUpdate = false;

    // 1. Time Check (Heartbeat every 30s - User requested or Forced)
    if (force ||
        _lastBroadcastTime == null ||
        now.difference(_lastBroadcastTime!).inSeconds >= 30) {
      shouldUpdate = true;
    }

    // 2. Distance Check (Move > 10m)
    if (!shouldUpdate && _lastBroadcastLocation != null) {
      final dist = Geolocator.distanceBetween(
        _lastBroadcastLocation!.latitude,
        _lastBroadcastLocation!.longitude,
        pos.latitude,
        pos.longitude,
      );
      if (dist > 10) {
        shouldUpdate = true;
      }
    } else if (_lastBroadcastLocation == null) {
      shouldUpdate = true; // First update
    }

    if (shouldUpdate) {
      logger.debug(
          "📍 Broadcaster (Reactive): Upserting location ${pos.latitude}, ${pos.longitude}");
      try {
        final service = ref.read(mapServiceProvider);
        await service.updateLocation(user.id, pos.latitude, pos.longitude);
        _lastBroadcastLocation = pos;
        _lastBroadcastTime = now;
      } catch (e) {
        // Logged in Service
      }
    }
  }

  Future<void> _checkLocationPermissions() async {
    if (_isCheckingPermissions) return;
    _isCheckingPermissions = true;

    try {
      hapticService.lightImpact();
      bool serviceEnabled;
      LocationPermission permission;

      serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return;
      }

      permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          return;
        }
      }

      logger.debug("📍 Permission status: $permission");
      if (permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always) {
        // 1. Zoom to cached location immediately for responsiveness (non-blocking)
        if (_currentLocation != null && mapController != null) {
          logger.debug("📍 Recentering to cached location: $_currentLocation");
          unawaited(mapController!.animateCamera(
            CameraUpdate.newLatLngZoom(_currentLocation!, 15),
            duration: const Duration(milliseconds: 800),
          ));
        }

        // 2. ALWAYS try to get a fresh location to ensure accuracy (non-blocking)
        unawaited(() async {
          try {
            logger.debug("📍 Fetching fresh position...");
            final position = await Geolocator.getCurrentPosition(
                desiredAccuracy: LocationAccuracy.high,
                timeLimit: const Duration(seconds: 10));

            final freshLatLng = LatLng(position.latitude, position.longitude);
            logger.debug("📍 Got fresh position: $freshLatLng");

            _updateOwnLocation(freshLatLng);

            if (mapController != null && mounted) {
              unawaited(mapController!.animateCamera(
                CameraUpdate.newLatLngZoom(freshLatLng, 15),
                duration: const Duration(milliseconds: 800),
              ));
            }
          } catch (e) {
            // Just a timeout/fail, we will rely on the stream. Not a critical warning.
            logger.debug(
                "ℹ️ Location check timed out (expected on some devices), waiting for stream...",
                error: e);
            // Fallback to last known position
            try {
              // getLastKnownPosition is not supported on Web
              if (!kIsWeb) {
                final position = await Geolocator.getLastKnownPosition();
                if (position != null && mapController != null && mounted) {
                  logger.debug("📍 Using last known position: $position");
                  unawaited(mapController!.animateCamera(
                    CameraUpdate.newLatLngZoom(
                      LatLng(position.latitude, position.longitude),
                      15,
                    ),
                    duration: const Duration(milliseconds: 800),
                  ));
                }
              }
            } catch (e2) {
              logger.error("❌ Could not get any location", error: e2);
            }
          }
        }());
      }
    } finally {
      _isCheckingPermissions = false;
    }
  }

  bool _isCheckingPermissions = false;

  bool _isStyleLoaded = false; // Guard for Annotation Manager

  void _onMapCreated(MapLibreMapController controller) async {
    mapController = controller;
    controller.onCircleTapped.add(_onCircleTapped);
    controller.onSymbolTapped.add(_onSymbolTapped);

    // RESET flag for new controller instance
    _resetMarkerTracking();
    setState(() {
      _isStyleLoaded = false;
    });
  }

  void _onStyleLoaded() async {
    if (!mounted) return;

    logger.debug("🗺️ Map Style Loaded - Initializing Markers");

    // A (re)loaded style comes with fresh, empty annotation managers.
    _resetMarkerTracking();

    // Load custom markers FIRST
    await _loadCustomMarkers();

    if (mounted) {
      setState(() {
        _isStyleLoaded = true;
      });
      _updateMapMarkers(); // Draw initial markers
    }
  }

  // ... (lines 498-761 logic omitted, jumping to updateMapMarkers)

  // _startLocationUpdates REMOVED - using userLocationProvider in build()

  // _subscribeToPeers REMOVED - using peersProvider in build()

  void _subscribeToRequests() {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    logger.debug("📨 Subscribing to incoming requests");
    _requestsSubscription = supabase
        .from('collab_requests')
        .stream(primaryKey: ['id'])
        .eq('receiver_id', user.id)
        // Stream filters allow only one eq(); filter status client-side and
        // cap the window to the most recent requests.
        .order('created_at', ascending: false)
        .limit(50)
        .listen((List<Map<String, dynamic>> data) {
          for (var request in data) {
            if (request['status'] == 'pending') {
              // Deduplicate using ID
              if (!_seenRequests.contains(request['id'])) {
                _seenRequests.add(request['id']);
                if (mounted) _showRequestDialog(request);
              }
            }
          }
        }, onError: (error, stackTrace) {
          logger.error('❌ Error in collab_requests stream: $error',
              error: error, stackTrace: stackTrace);
        });
  }

  Future<void> _showRequestDialog(Map<String, dynamic> request) async {
    // Fetch sender profile for better UX
    final senderId = request['sender_id'];
    Map<String, dynamic>? senderProfile;
    try {
      senderProfile = await supabase
          .from('public_profiles')
          .select()
          .eq('user_id', senderId)
          .maybeSingle();
    } catch (e) {
      logger.error("Error fetching sender profile", error: e);
    }

    final senderName = senderProfile != null
        ? (senderProfile['intent_tag'] ?? 'A Peer')
        : 'A Peer';
    final isTutor = senderProfile?['is_tutor'] ?? false;

    if (!mounted) return;

    ref.read(isModalOpenProvider.notifier).state = true;
    showDialog(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return PointerInterceptor(
          child: AlertDialog(
            backgroundColor: theme.dialogTheme.backgroundColor,
            title: Text("Collab Request", style: theme.textTheme.titleLarge),
            content: Text(
              "$senderName wants to collaborate!",
              style: theme.textTheme.bodyMedium,
            ),
            actions: [
              TextButton(
                onPressed: () {
                  hapticService.lightImpact();
                  Navigator.pop(context);
                  _respondToRequest(request['id'], request['sender_id'], false);
                },
                child: const Text("Reject",
                    style: TextStyle(color: Colors.redAccent)),
              ),
              ElevatedButton(
                onPressed: () {
                  hapticService.mediumImpact();
                  Navigator.pop(context);
                  _respondToRequest(request['id'], request['sender_id'], true);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: isTutor ? Colors.amber : Colors.cyanAccent,
                  foregroundColor: Colors.black,
                ),
                child: const Text("Accept"),
              ),
            ],
          ),
        );
      },
    ).then((_) {
      if (mounted) ref.read(isModalOpenProvider.notifier).state = false;
    });
  }

  void _setupPresence() {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    _presenceChannel = supabase.channel('map-presence');

    _presenceChannel?.onPresenceSync((payload) {
      if (!mounted) return;

      try {
        final dynamic rawState = _presenceChannel?.presenceState();

        final onlineIds = <String>{};

        // Handle Map<String, List<Presence>> (Standard)
        if (rawState is Map) {
          for (var entry in rawState.entries) {
            // entry.value is usually List<Presence>
            if (entry.value is List) {
              final list = entry.value as List;
              for (var item in list) {
                // item is Presence
                if (item is Presence) {
                  if (item.payload['user_id'] != null) {
                    onlineIds.add(item.payload['user_id'].toString());
                  }
                } else if (item is Map) {
                  // Fallback if it's a raw Map
                  if (item['user_id'] != null) {
                    onlineIds.add(item['user_id'].toString());
                  }
                }
              }
            }
          }
        }
        // Handle List<Presence> (Edge case or specific library version)
        else if (rawState is List) {
          for (var item in rawState) {
            // Access dynamically to support SinglePresenceState structure
            final dItem = item as dynamic;
            try {
              // SinglePresenceState has 'presences' list
              // Check if it has 'presences' property
              var presences = <dynamic>[];
              try {
                presences = dItem.presences as List? ?? [];
              } catch (_) {
                // May actually be a list of Presence directly?
                if (item is Presence) presences.add(item);
              }

              for (var p in presences) {
                final pDyn = p as dynamic;
                final payload = pDyn.payload;
                if (payload != null && payload['user_id'] != null) {
                  onlineIds.add(payload['user_id'].toString());
                }
              }
            } catch (e2) {
              // ignore
            }
          }
        }

        _onlineUserIds = onlineIds; // Markers only; no page rebuild.
        _updateMapMarkers();
      } catch (e) {
        logger.warning("Error parsing presence state", error: e);
      }
    });

    _presenceChannel?.subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        _updatePresenceTracking();
      } else if (status == RealtimeSubscribeStatus.channelError) {
        logger.error("❌ Presence channel error: $error");
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        logger.warning("⚠️ Presence channel timed out");
      }
    });
  }

  void _updatePresenceTracking() {
    final user = supabase.auth.currentUser;
    if (user == null || _presenceChannel == null) return;

    if (_isStudyMode) {
      _presenceChannel?.track({'user_id': user.id});
    } else {
      _presenceChannel?.untrack();
    }
  }

  Future<void> _respondToRequest(
      String requestId, String senderId, bool accept) async {
    try {
      final myId = supabase.auth.currentUser?.id;
      if (myId == null) return;

      if (accept) {
        // CRITICAL: Find the corresponding match record first
        final matchRecord = await supabase
            .from('serendipity_matches')
            .select()
            .or('and(user_a.eq.$senderId,user_b.eq.$myId),and(user_a.eq.$myId,user_b.eq.$senderId)')
            .eq('accepted', false)
            .maybeSingle();

        if (matchRecord != null) {
          // Use the new RPC to accept the match atomically
          logger.info("🚀 Accepting match via RPC from notification dialog...");
          final matchingService = MatchingService();
          final success =
              await matchingService.expressInterest(matchRecord['id']);

          if (success) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text("Match Accepted & Connected!"),
                  backgroundColor: Colors.green,
                ),
              );

              // AUTO-NAVIGATE RECEIVER TO CHAT
              try {
                final profileData = await supabase
                    .from('public_profiles')
                    .select()
                    .eq('user_id', senderId)
                    .maybeSingle();

                if (profileData != null && mounted) {
                  final profile = UserProfile.fromJson(profileData);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ChatPage(otherUser: profile),
                    ),
                  );
                }
              } catch (e) {
                logger.error("Error navigating to chat after acceptance",
                    error: e);
              }
            }
          } else {
            throw Exception("accept_match RPC failed");
          }
        } else {
          // Fallback: Old collab_request without match (legacy)
          logger.warning(
              "No match found for request $requestId, using legacy accept");
          await supabase.rpc('create_connection_safe', params: {
            'uid1': senderId,
            'uid2': myId,
          });
          await supabase.from('collab_requests').update({
            'status': 'accepted',
          }).eq('id', requestId);

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text("Request Accepted & Connected!"),
                backgroundColor: Colors.green,
              ),
            );
          }
        }
      } else {
        // Rejecting
        await supabase.from('collab_requests').update({
          'status': 'rejected',
        }).eq('id', requestId);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Request Rejected"),
              backgroundColor: Colors.grey,
            ),
          );
        }
      }
    } catch (e) {
      logger.error("Error responding to request", error: e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Error: $e"), backgroundColor: Colors.red),
        );
      }
    }
  }

  /// Markers currently on the map, keyed by a stable id ("spot:<id>",
  /// "peer:<userId>"), plus a signature of the options/data each was drawn
  /// with. Lets [_updateMapMarkers] change only what actually changed instead
  /// of clearing and redrawing everything on every update.
  final Map<String, Symbol> _drawnSymbols = {};
  final Map<String, String> _drawnSignatures = {};
  Symbol? _meSymbol;
  Circle? _mePulse;
  bool _markersDirty = false;

  /// Forget tracked annotations (the map drops them when its style reloads).
  void _resetMarkerTracking() {
    _drawnSymbols.clear();
    _drawnSignatures.clear();
    _meSymbol = null;
    _mePulse = null;
  }

  String _markerSignature(SymbolOptions options, Map<String, dynamic> data) =>
      jsonEncode([options.toJson(), data]);

  Future<void> _updateMapMarkers() async {
    if (!mounted || mapController == null || !_isStyleLoaded) return;
    if (_isUpdatingMarkers) {
      _markersDirty = true; // Run again once the current pass finishes.
      return;
    }

    _isUpdatingMarkers = true;
    _markersDirty = false;

    // Get latest profile snapshot (or watch it in build)
    final myProfile = ref.read(myProfileProvider).value;

    try {
      // 0. Study spots (bottom layer)
      if (!mounted) return;

      final List<SymbolOptions> spotOptions = [];
      final List<Map<String, dynamic>> spotData = [];

      // Sort: Sponsored LAST to render on top
      final sortedSpots = List<StudySpot>.from(_studySpots);
      sortedSpots.sort((a, b) {
        if (a.isSponsored && !b.isSponsored) return 1;
        if (!a.isSponsored && b.isSponsored) return -1;
        return 0;
      });

      for (var spot in sortedSpots) {
        // FILTER: Check Sponsored / Regular
        if (spot.isSponsored && !_filters.showSponsoredSpots) continue;
        if (!spot.isSponsored && !_filters.showRegularSpots) continue;

        // COLLISION AVOIDANCE: If spot is under me, DO NOT DRAW IT.
        if (_currentLocation != null) {
          final dist = Geolocator.distanceBetween(_currentLocation!.latitude,
              _currentLocation!.longitude, spot.latitude, spot.longitude);
          if (dist < 20) {
            continue;
          }
        }

        try {
          final style = _getSpotSymbolStyle(spot);
          // DEFENSIVE: Ensure geometry is valid
          if (style.geometry == null ||
              !style.geometry!.latitude.isFinite ||
              !style.geometry!.longitude.isFinite) {
            continue;
          }

          spotOptions.add(style);
          spotData.add({
            'is_study_spot': true,
            'spot_id': spot.id,
            'is_verified': spot.isVerified,
            'is_sponsored': spot.isSponsored,
          });
        } catch (e) {
          logger.warning("Failed to prepare study spot ${spot.name}", error: e);
        }
      }


      final List<SymbolOptions> peerOptions = [];
      final List<Map<String, dynamic>> peerDataList = [];

      for (var peer in _peers.values) {
        final geometry = peer.location;
        if (geometry == null) {
          continue;
        }

        // SKIP MYSELF
        if (peer.userId == supabase.auth.currentUser?.id) {
          continue;
        }

        // --- VISIBILITY & LIVE STATUS ---
        bool isOnline = _onlineUserIds.contains(peer.userId);
        bool isRecent = false;
        int minutesAgo = 9999;

        if (peer.lastUpdated != null) {
          final nowUtc = DateTime.now().toUtc();
          final lastUpdateUtc = peer.lastUpdated!.isUtc
              ? peer.lastUpdated!
              : peer.lastUpdated!.toUtc();

          final diff = nowUtc.difference(lastUpdateUtc);
          minutesAgo = diff.inMinutes.abs();

          if (minutesAgo <= 30) {
            isRecent = true;
          }
        }

        // STRICT FILTER
        if (!isOnline && !isRecent) {
          continue;
        }

        // Opacity is always 1.0 since we only show active users
        double opacity = 1.0;

        // --- FILTERS ---
        // 1. Tutors (Only show if Verified)
        if (peer.isTutor && peer.isVerifiedTutor && !_filters.showTutors) {
          continue;
        }
        // 2. Students (Include Unverified Tutors)
        if ((!peer.isTutor || !peer.isVerifiedTutor) &&
            !_filters.showStudents) {
          continue;
        }

        // 3. Classmates (New)
        if (_filters.showClassmates) {
          if (myProfile == null) {
            continue; // Can't filter if we don't know who I am
          }
          final myClasses = myProfile.currentClasses;
          final peerClasses = peer.currentClasses;
          final common = myClasses.toSet().intersection(peerClasses.toSet());
          if (common.isEmpty) continue;
        }

        // 5. Min Rating
        if (peer.isTutor &&
            peer.averageRating != null &&
            peer.averageRating! < _filters.minRating) {
          continue;
        }

        try {
          if (!mounted) break;

          // DEFENSIVE: Ensure geometry is valid
          if (!geometry.latitude.isFinite || !geometry.longitude.isFinite) {
            continue;
          }

          // SANITIZE DATA
          final pData = peer.toJson();
          pData.remove('bio_embedding');
          pData.remove('verification_document_url');

          peerOptions.add(SymbolOptions(
            geometry: geometry,
            iconImage: (peer.isTutor && peer.isVerifiedTutor)
                ? 'marker_tutor'
                : 'marker_student',
            iconSize: _getMarkerScale() * 1.375,
            iconOpacity: opacity,
            zIndex: 10,
          ));
          peerDataList.add(pData);
        } catch (e) {
          logger.warning("⚠️ Failed to prepare symbol: ${e.toString()}",
              error: e);
        }
      }


      // Desired state, keyed by stable id.
      final desiredOptions = <String, SymbolOptions>{};
      final desiredData = <String, Map<String, dynamic>>{};
      for (var i = 0; i < spotOptions.length; i++) {
        final key = 'spot:${spotData[i]['spot_id']}';
        desiredOptions[key] = spotOptions[i];
        desiredData[key] = spotData[i];
      }
      for (var i = 0; i < peerOptions.length; i++) {
        final key = 'peer:${peerDataList[i]['user_id']}';
        desiredOptions[key] = peerOptions[i];
        desiredData[key] = peerDataList[i];
      }

      await _applySymbolDiff(desiredOptions, desiredData);
      await _updateMeMarker(myProfile);
    } catch (e) {
      logger.error("❌ Error updating map markers", error: e);
    } finally {
      _isUpdatingMarkers = false;
      if (_markersDirty && mounted) _updateMapMarkers();
    }
  }

  /// Remove symbols that are gone or changed, then add new/changed ones.
  Future<void> _applySymbolDiff(Map<String, SymbolOptions> desiredOptions,
      Map<String, Map<String, dynamic>> desiredData) async {
    final controller = mapController;
    if (controller == null) return;

    final toRemove = <String>[];
    final toAdd = <String>[];
    final signatures = <String, String>{};

    for (final key in _drawnSymbols.keys) {
      if (!desiredOptions.containsKey(key)) toRemove.add(key);
    }
    for (final entry in desiredOptions.entries) {
      final sig = _markerSignature(entry.value, desiredData[entry.key]!);
      signatures[entry.key] = sig;
      if (_drawnSignatures[entry.key] != sig) {
        // New, or changed (symbol data can't be updated in place).
        if (_drawnSymbols.containsKey(entry.key)) toRemove.add(entry.key);
        toAdd.add(entry.key);
      }
    }

    if (toRemove.isNotEmpty) {
      try {
        await controller.removeSymbols(
            toRemove.map((k) => _drawnSymbols[k]!).toList());
      } catch (e) {
        logger.debug("⚠️ removeSymbols failed (ignoring)", error: e);
      }
      for (final k in toRemove) {
        _drawnSymbols.remove(k);
        _drawnSignatures.remove(k);
      }
    }

    if (toAdd.isNotEmpty && mounted) {
      final added = await controller.addSymbols(
        toAdd.map((k) => desiredOptions[k]!).toList(),
        toAdd.map((k) => desiredData[k]!).toList(),
      );
      for (var i = 0; i < added.length && i < toAdd.length; i++) {
        _drawnSymbols[toAdd[i]] = added[i];
        _drawnSignatures[toAdd[i]] = signatures[toAdd[i]]!;
      }
    }
  }

  /// Draw or move the "me" marker (and study-mode pulse) in place.
  Future<void> _updateMeMarker([UserProfile? myProfile]) async {
    final controller = mapController;
    if (controller == null || !_isStyleLoaded || !mounted) return;
    myProfile ??= ref.read(myProfileProvider).value;
    final loc = _currentLocation;

    if (loc == null || !loc.latitude.isFinite || !loc.longitude.isFinite) {
      // Normal during startup, no need to warn
      return;
    }

    // Pulse: ONLY while "Study Mode" (Ghost Mode disabled) is on
    try {
      if (_isStudyMode) {
        if (_mePulse == null) {
          _mePulse = await controller.addCircle(
            CircleOptions(
              geometry: loc,
              circleColor: '#00FF00',
              circleOpacity: 0.3,
              circleRadius: kIsWeb ? 18.0 : 28.0,
              circleStrokeWidth: 2,
              circleStrokeColor: '#00FF00',
              circleBlur: 0.6,
            ),
            {'is_me': true, 'is_pulse': true},
          );
        } else if (_mePulse!.options.geometry != loc) {
          await controller.updateCircle(_mePulse!, CircleOptions(geometry: loc));
        }
      } else if (_mePulse != null) {
        await controller.removeCircle(_mePulse!);
        _mePulse = null;
      }
    } catch (e) {
      logger.warning("⚠️ Failed to draw my pulse", error: e);
    }

    // Core dot (always visible)
    try {
      String myIcon = 'marker_student';
      if (myProfile != null) {
        if (myProfile.isBusinessOwner) {
          myIcon = 'marker_sponsored';
        } else if (myProfile.isTutor) {
          myIcon = 'marker_tutor';
        }
      }
      final options = SymbolOptions(
        geometry: loc,
        iconImage: myIcon,
        iconSize: _getMarkerScale() * 1.25,
        iconOpacity: 1.0,
        zIndex: 999, // Keep "me" on top
      );

      if (_meSymbol == null) {
        _meSymbol = await controller.addSymbol(options, {'is_me': true});
      } else {
        final current = _meSymbol!.options;
        if (current.geometry != loc ||
            current.iconImage != myIcon ||
            current.iconSize != options.iconSize) {
          await controller.updateSymbol(_meSymbol!, options);
        }
      }
    } catch (e) {
      logger.warning("⚠️ Failed to draw 'Me' symbol", error: e);
    }
  }

  void _onCircleTapped(Circle circle) {
    if (circle.data != null) {
      _handleMarkerTap(Map<String, dynamic>.from(circle.data as Map));
    }
  }

  void _onSymbolTapped(Symbol symbol) {
    if (symbol.data != null) {
      _handleMarkerTap(Map<String, dynamic>.from(symbol.data as Map));
    }
  }

  void _handleMarkerTap(Map<String, dynamic> data) {
    hapticService.selectionClick();

    // Check for Study Spot
    if (data['is_study_spot'] == true) {
      final spotId = data['spot_id'];
      final spot = _studySpots.firstWhere((s) => s.id == spotId,
          orElse: () => _studySpots.first); // fallback safe
      _showStudySpotDetails(spot);
      return;
    }

    if (data['is_me'] == true) {
      final myProfile = ref.read(myProfileProvider).value;
      if (myProfile != null) {
        _showProfileDrawer(myProfile.toJson());
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Syncing profile... please wait.")),
        );
      }
      return;
    }
    _showProfileDrawer(data);
  }

  void _showStudySpotDetails(StudySpot spot) {
    ref.read(isModalOpenProvider.notifier).state = true;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => PointerInterceptor(
        child: StudySpotDetailsSheet(spot: spot),
      ),
    ).then((_) {
      if (mounted) ref.read(isModalOpenProvider.notifier).state = false;
    });
  }

  void _showProfileDrawer(Map<String, dynamic> data) {
    ref.read(isModalOpenProvider.notifier).state = true;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        final profile = UserProfile.fromJson(data);
        return PointerInterceptor(
          child: GlassProfileDrawer(profile: profile),
        );
      },
    ).then((_) {
      if (mounted) ref.read(isModalOpenProvider.notifier).state = false;
    });
  }

  Future<void> _goGhost() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    _updatePresenceTracking(); // UNTRACK instantly

    try {
      final service = ref.read(mapServiceProvider);
      await service.goGhost(user.id);

      // Reset broadcast state so next broadcast is immediate when resumed
      _lastBroadcastLocation = null;
      _lastBroadcastTime = null;
    } catch (e) {
      // Logged in Service
    }
  }

  Widget _buildGlassControl({
    required VoidCallback onPressed,
    required Widget child,
    String? tooltip,
    bool isMini = false,
    Color? activeColor,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final size = isMini ? 44.0 : 56.0;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: ClipOval(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Material(
            color: (activeColor ?? (isDark ? Colors.black : Colors.white))
                .withValues(alpha: 0.7),
            child: InkWell(
              onTap: onPressed,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // Watch unread count
    final unreadChatCount = ref.watch(totalUnreadMessagesProvider).value ?? 0;

    // RIVERPOD LISTENERS
    // 1. Location
    ref.listen(userLocationProvider, (previous, next) {
      next.whenData((pos) {
        _updateOwnLocation(pos);
      });
    });

    // Watch Ghost Mode to ensure rebuilds
    ref.watch(ghostModeProvider);

    // 2. Peers
    ref.listen(peersProvider, (previous, next) {
      next.whenData((data) {
        // logger.debug("📍 Peers update received: ${data.length} profiles");
        final newPeers = <String, UserProfile>{};
        for (var profile in data) {
          newPeers[profile.userId] = profile;
        }
        // Not read by build(): update markers without rebuilding the page.
        _peers = newPeers;
        _updateMapMarkers();
      });
    });

    // 3. Study Spots
    ref.listen(studySpotsProvider, (previous, next) {
      next.whenData((spots) {
        setState(() => _studySpots = spots);
        _updateMapMarkers();
      });
    });

    // 4. Watch for match acceptance to turn off SOS (Instant UI feedback)
    ref.listen(pendingMatchesProvider, (previous, next) {
      if (previous?.hasValue == true && next.hasValue) {
        if (next.value!.length < previous!.value!.length) {
          logger.info("📡 Match status changed, refreshing SOS signal status.");
          ref.read(activeStruggleSignalProvider.notifier).refresh();
        }
      }
    });

    // 4. Trigger marker update when Profile loads (Fix for "Me" icon delay)
    ref.listen(myProfileProvider, (previous, next) {
      if (next.hasValue && previous?.hasValue != true) {
        _updateMapMarkers();
      }
    });

    // Listen to Ghost Mode changes
    ref.listen<AsyncValue<bool>>(ghostModeProvider, (prev, next) async {
      final wasGhost = prev?.value ?? false; // Default false (Visible)
      final isGhost = next.value ?? false;

      // Check for transition
      if (wasGhost != isGhost) {
        if (isGhost) {
          logger.debug("👻 Ghost Mode Enabled: Clearing location and presence");
          final messenger = ScaffoldMessenger.of(context);

          try {
            await _goGhost();
            if (mounted) _updatePresenceTracking();
          } catch (e) {
            logger.error("Failed to go ghost, reverting UI", error: e);
            // Revert user-visible state
            if (mounted) {
              ref.read(ghostModeProvider.notifier).setGhostMode(false);
              messenger.showSnackBar(
                SnackBar(
                    content: Text("Failed to enable Ghost Mode: $e"),
                    backgroundColor: Colors.red),
              );
            }
          }
        } else {
          logger.debug("👻 Ghost Mode Disabled: Broadcasting location");
          // Becoming visible
          if (_currentLocation != null) {
            // FORCE Update immediately (bypass throttle)
            _lastBroadcastLocation = null;
            _broadcastLocationThrottle(_currentLocation!);
          }
          _updatePresenceTracking();
        }
      }
    });

    final isModalOpen = ref.watch(isModalOpenProvider);

    return Scaffold(
      body: Stack(
        children: [
          // ... MapLibreMap ...
          if (_initialPosition != null)
            Stack(
              children: [
                IgnorePointer(
                  ignoring: isModalOpen,
                  child: MapLibreMap(
                    onMapCreated: _onMapCreated,
                    onStyleLoadedCallback: _onStyleLoaded,
                    initialCameraPosition: _initialPosition!,
                    styleString: isDark ? _darkMapStyle : _lightMapStyle,
                    myLocationEnabled: false,
                    trackCameraPosition: true,
                    onCameraIdle: _onCameraIdle,
                    onCameraMove: _onCameraMove,
                    // NUCLEAR OPTION: Disable at the source
                    scrollGesturesEnabled: !isModalOpen,
                    zoomGesturesEnabled: !isModalOpen,
                    tiltGesturesEnabled: !isModalOpen,
                    rotateGesturesEnabled: !isModalOpen,
                    doubleClickZoomEnabled: !isModalOpen,
                    onMapClick: (point, latlng) {
                      // Removed click-to-dismiss as per user request
                    },
                  ),
                ),
                // Redundant blocker for Web/PlatformView gesture issues
                if (isModalOpen)
                  PointerInterceptor(
                    child: Positioned.fill(
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (_) {},
                        onPointerMove: (_) {},
                        onPointerUp: (_) {},
                        onPointerCancel: (_) {},
                        onPointerSignal: (_) {}, // Block scroll wheel
                        child: GestureDetector(
                          onScaleUpdate: (_) {},
                          onTap: () {},
                          behavior: HitTestBehavior.opaque,
                          child: Container(
                              color: Colors.black.withValues(alpha: 0.01)),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          else
            const Center(child: CircularProgressIndicator()),

          // "Search Area" Button (Top Center, below Dynamic Island)
          if (_showSearchThisArea)
            Positioned(
              top: 100,
              left: 0,
              right: 0,
              child: Center(
                child: GestureDetector(
                  onTap: () {
                    hapticService.mediumImpact();
                    _fetchStudySpots(userTriggered: true);
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.onPrimary,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: isDark ? 0.5 : 0.2),
                          blurRadius: 8,
                          offset: const Offset(0, 4),
                        )
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.search,
                            color: theme.colorScheme.primary, size: 22),
                        const SizedBox(width: 6),
                        Text(
                          "Search This Area",
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Loading Pill (Top Center)
          if (_isFetchingSpots)
            Positioned(
              top: 100,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: theme.dividerColor.withValues(alpha: 0.1)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        "Loading spots...",
                        style: TextStyle(
                          color: theme.colorScheme.onSurface,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // "Recenter" Button (Bottom Left - Below SOS)
          Positioned(
            bottom: 40,
            left: 20,
            child: _buildGlassControl(
              onPressed: _checkLocationPermissions,
              child: Icon(Icons.my_location,
                  color: isDark ? Colors.white : Colors.black87),
              tooltip: "Recenter",
            ),
          ),

          // Serendipity SOS Button (Bottom Left - Above Recenter)
          // Always visible - Serendipity is now a core feature
          Positioned(
            bottom: 110,
            left: 20,
            child: PointerInterceptor(
              // Consumer scopes location-driven rebuilds to this widget only.
              child: Consumer(
                builder: (context, ref, _) => StruggleStatusWidget(
                    currentLocation: ref.watch(userLocationProvider).value ??
                        _currentLocation),
              ),
            ),
          ),

          // "Simulate Bot" Button (Top Left - DEV ONLY)
          Positioned(
            top: 60,
            left: 20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildGlassControl(
                  isMini: true,
                  onPressed: () {
                    hapticService.lightImpact();
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (context) => const ProfilePage()),
                    ).then((_) {
                      // Settings handled by provider
                    });
                  },
                  child: Consumer(
                    builder: (context, ref, _) {
                      final myProfile = ref.watch(myProfileProvider).value;
                      if (myProfile?.avatarUrl != null) {
                        return CircleAvatar(
                          backgroundImage:
                              myProfile!.avatarUrl!.startsWith('assets/')
                                  ? AssetImage(myProfile.avatarUrl!)
                                      as ImageProvider
                                  : CachedNetworkImageProvider(
                                      myProfile.avatarUrl!),
                          radius: 18,
                        );
                      } else {
                        return Icon(Icons.person,
                            color: isDark ? Colors.white : Colors.black87);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 16),
                // Chat Button (NEW)
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    _buildGlassControl(
                      isMini: true,
                      onPressed: () {
                        hapticService.lightImpact();
                        Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => const ConversationsPage()))
                            .then((_) {
                          // Refresh message count on return - Handled by Riverpod subscription
                          ref.invalidate(totalUnreadMessagesProvider);
                        });
                      },
                      child: Icon(Icons.chat_bubble_outline,
                          color: isDark ? Colors.white : Colors.black87),
                    ),
                    if (unreadChatCount > 0)
                      Positioned(
                        right: -2,
                        top: -2,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondary,
                            shape: BoxShape.circle,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 18,
                            minHeight: 18,
                          ),
                          child: Text(
                            '$unreadChatCount',
                            style: TextStyle(
                              color: theme.colorScheme.onSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                // Notifications Bell
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    _buildGlassControl(
                      isMini: true,
                      onPressed: () {
                        hapticService.lightImpact();
                        Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => const NotificationsPage()))
                            .then((_) {
                          // Refresh count on return
                          _subscribeToNotifications();
                        });
                      },
                      child: Icon(Icons.notifications,
                          color: isDark ? Colors.white : Colors.black87),
                    ),
                    if (_unreadSystemCount > 0)
                      Positioned(
                        right: -2,
                        top: -2,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.error,
                            shape: BoxShape.circle,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 18,
                            minHeight: 18,
                          ),
                          child: Text(
                            '$_unreadSystemCount',
                            style: TextStyle(
                              color: theme.colorScheme.onError,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                // Live/Ghost Mode Toggle
                _buildGlassControl(
                  isMini: true,
                  activeColor: _isStudyMode ? theme.primaryColor : null,
                  onPressed: () {
                    final currentGhost =
                        ref.read(ghostModeProvider).value ?? false;
                    final newGhost = !currentGhost;
                    hapticService.mediumImpact();
                    ref.read(ghostModeProvider.notifier).setGhostMode(newGhost);
                  },
                  child: Icon(
                    _isStudyMode ? Icons.visibility : Icons.visibility_off,
                    color: _isStudyMode
                        ? Colors.white
                        : (isDark ? Colors.white : Colors.black87),
                  ),
                  tooltip: _isStudyMode ? "LIVE Mode" : "GHOST Mode",
                ),

                const SizedBox(height: 16),

                // Map Filter Widget (Moved here for equal spacing)
                PointerInterceptor(
                  child: MapFilterWidget(
                    currentFilters: _filters,
                    isExpanded: _isFilterExpanded,
                    onToggle: () {
                      hapticService.selectionClick();
                      setState(() => _isFilterExpanded = !_isFilterExpanded);
                    },
                    onFilterChanged: (newFilters) {
                      setState(() => _filters = newFilters);
                      hapticService.mediumImpact();
                      _updateMapMarkers();
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
