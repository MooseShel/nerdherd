// The privacy change (public_profiles view, get_nearby_peers RPC) means other
// users' rows arrive without private columns. These tests pin down that the
// model still parses them, and that missing private data falls back to safe
// defaults rather than throwing.
import 'package:flutter_test/flutter_test.dart';
import 'package:nerd_herd/models/user_profile.dart';

/// Exactly the columns public.public_profiles exposes (migration 20261217020000).
Map<String, dynamic> publicViewRow() => {
      'user_id': 'u1',
      'full_name': 'Ada L.',
      'avatar_url': 'https://cdn.example/a.png',
      'bio': 'Loves proofs',
      'intent_tag': 'Studying',
      'current_classes': ['MATH 2413', 'COSC 1336'],
      'is_tutor': true,
      'is_verified_tutor': true,
      'is_business_owner': false,
      'hourly_rate': 25,
      'university_id': 'uni-1',
      'average_rating': 4.67,
      'review_count': 3,
      'study_style_social': 0.2,
      'study_style_temporal': 0.9,
      'is_active': true,
      'last_updated': '2026-12-16T10:00:00Z',
    };

/// Exactly the keys get_nearby_peers returns.
Map<String, dynamic> nearbyPeerRow() => {
      'user_id': 'u2',
      'full_name': 'Grace H.',
      'avatar_url': null,
      'bio': null,
      'is_tutor': false,
      'is_verified_tutor': false,
      'is_business_owner': false,
      'current_classes': <String>[],
      'intent_tag': null,
      'university_id': null,
      'average_rating': null,
      'review_count': 0,
      'hourly_rate': null,
      'study_style_social': 0.5,
      'study_style_temporal': 0.5,
      'lat': 29.7604,
      'long': -95.3698,
      'last_updated': '2026-12-16T10:00:00Z',
    };

void main() {
  group('public_profiles row', () {
    test('parses display fields and the new rating columns', () {
      final p = UserProfile.fromJson(publicViewRow());
      expect(p.userId, 'u1');
      expect(p.fullName, 'Ada L.');
      expect(p.isVerifiedTutor, isTrue);
      expect(p.currentClasses, ['MATH 2413', 'COSC 1336']);
      expect(p.averageRating, 4.67);
      expect(p.reviewCount, 3);
      expect(p.studyStyleSocial, 0.2);
      expect(p.studyStyleTemporal, 0.9);
    });

    test('private fields fall back to safe defaults', () {
      final p = UserProfile.fromJson(publicViewRow());
      expect(p.walletBalance, 0.0);
      expect(p.isAdmin, isFalse);
      expect(p.isBanned, isFalse);
      expect(p.stripeCustomerId, isNull);
      expect(p.address, isNull);
      expect(p.location, isNull, reason: 'the view never exposes location');
    });

    test('integer ratings from the API still parse as doubles', () {
      final p = UserProfile.fromJson(publicViewRow()..['average_rating'] = 5);
      expect(p.averageRating, 5.0);
    });
  });

  group('get_nearby_peers row', () {
    test('builds a location from lat/long', () {
      final p = UserProfile.fromJson(nearbyPeerRow());
      expect(p.location, isNotNull);
      expect(p.location!.latitude, 29.7604);
      expect(p.location!.longitude, -95.3698);
    });

    test('an unrated user has no rating and zero reviews', () {
      final p = UserProfile.fromJson(nearbyPeerRow());
      expect(p.averageRating, isNull);
      expect(p.reviewCount, 0);
    });

    test('nullable display fields are tolerated', () {
      final p = UserProfile.fromJson(nearbyPeerRow());
      expect(p.bio, isNull);
      expect(p.avatarUrl, isNull);
      expect(p.currentClasses, isEmpty);
    });
  });

  group('own profiles row', () {
    test('keeps private fields when present', () {
      final p = UserProfile.fromJson({
        ...publicViewRow(),
        'wallet_balance': 42.5,
        'stripe_customer_id': 'cus_123',
        'is_admin': false,
      });
      expect(p.walletBalance, 42.5);
      expect(p.stripeCustomerId, 'cus_123');
    });
  });
}
