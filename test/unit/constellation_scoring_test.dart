import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nerd_herd/models/struggle_signal.dart';
import 'package:nerd_herd/models/user_profile.dart';
import 'package:nerd_herd/services/constellation_service.dart';
import 'package:nerd_herd/services/logger_service.dart';

class _Silent extends LogOutput {
  @override
  void output(OutputEvent event) {}
}

StruggleSignal _signal(String subject) => StruggleSignal(
      id: 's1',
      userId: 'me',
      subject: subject,
      confidenceLevel: 2,
      latitude: 29.7604,
      longitude: -95.3698,
      createdAt: DateTime(2026, 12, 1),
      expiresAt: DateTime(2026, 12, 2),
    );

UserProfile _user({
  List<String> classes = const [],
  bool tutor = false,
  String? intent,
  double social = 0.5,
  double temporal = 0.5,
}) =>
    UserProfile(
      userId: 'u-${classes.join()}-$tutor-$intent',
      currentClasses: classes,
      isTutor: tutor,
      intentTag: intent,
      studyStyleSocial: social,
      studyStyleTemporal: temporal,
    );

void main() {
  setUpAll(() => logger.initialize(output: _Silent()));
  final svc = ConstellationService();
  final me = _user();

  group('distanceMeters', () {
    test('is zero for the same point', () {
      expect(
          svc.distanceMeters(29.76, -95.37, 29.76, -95.37), closeTo(0, 0.01));
    });

    test('one degree of latitude is ~111 km', () {
      expect(svc.distanceMeters(29, -95, 30, -95), closeTo(111195, 200));
    });

    test('Houston to Austin is ~235 km', () {
      final d = svc.distanceMeters(29.7604, -95.3698, 30.2672, -97.7431);
      expect(d, closeTo(235000, 3000));
    });

    test('is symmetric', () {
      expect(svc.distanceMeters(1, 2, 3, 4),
          closeTo(svc.distanceMeters(3, 4, 1, 2), 1e-6));
    });
  });

  group('isFuzzyMatch', () {
    test('exact and prefix matches', () {
      expect(svc.isFuzzyMatch('calculus', 'calculus'), isTrue);
      expect(svc.isFuzzyMatch('calculus', 'calc'), isTrue);
    });

    test('one typo is tolerated, two are not', () {
      expect(svc.isFuzzyMatch('physics', 'phyiscs'),
          isFalse); // transposition = 2 edits
      expect(svc.isFuzzyMatch('physics', 'physcs'), isTrue); // deletion
      expect(svc.isFuzzyMatch('chem', 'chen'), isTrue); // substitution
      expect(svc.isFuzzyMatch('bio', 'art'), isFalse);
    });

    test('empty strings never match', () {
      expect(svc.isFuzzyMatch('', 'math'), isFalse);
      expect(svc.isFuzzyMatch('math', ''), isFalse);
    });
  });

  group('scoreCandidate', () {
    test('a stranger far away with nothing in common scores near zero', () {
      final s = svc.scoreCandidate(_signal('MATH 2413'), me,
          _user(classes: ['ARTS 1301'], social: 1, temporal: 1), 1000, 1000);
      // Only the style component can contribute (opposite styles -> 0.025).
      expect(s, lessThan(0.05));
    });

    test('a classmate tutor next door is a strong match', () {
      final s = svc.scoreCandidate(_signal('MATH 2413 help'), me,
          _user(classes: ['MATH 2413 Calculus I'], tutor: true), 0, 1000);
      // class 0.30 + tutor 0.25 + skill 0.25 + proximity 0.15 + style 0.05
      expect(s, closeTo(1.0, 1e-9));
    });

    test('course codes match with or without a space', () {
      for (final cls in ['MATH 2413', 'MATH2413', 'math 2413 - Calculus I']) {
        final s = svc.scoreCandidate(
            _signal('MATH2413'), me, _user(classes: [cls]), 1000, 1000);
        expect(s, greaterThanOrEqualTo(0.30), reason: cls);
      }
    });

    test('exact course code match is worth more than being a tutor', () {
      final classmate = svc.scoreCandidate(
          _signal('COSC 3320'), me, _user(classes: ['cosc3320']), 500, 1000);
      final tutor = svc.scoreCandidate(
          _signal('COSC 3320'), me, _user(tutor: true), 500, 1000);
      expect(classmate, greaterThan(tutor));
    });

    test('abbreviations expand: "calc" matches a Calculus/Math class', () {
      final s = svc.scoreCandidate(_signal('calc homework'), me,
          _user(classes: ['Math tutoring']), 1000, 1000);
      // skill 0.25 + style 0.05
      expect(s, closeTo(0.30, 1e-9));
    });

    test('intent tag counts as a skill match', () {
      final s = svc.scoreCandidate(_signal('physics lab'), me,
          _user(intent: 'Physics study group'), 1000, 1000);
      expect(s, closeTo(0.30, 1e-9));
    });

    test('closer candidates score higher, all else equal', () {
      final near = svc.scoreCandidate(_signal('x'), me, _user(), 100, 1000);
      final far = svc.scoreCandidate(_signal('x'), me, _user(), 900, 1000);
      expect(near, greaterThan(far));
    });

    test('distance beyond the radius adds nothing (never negative)', () {
      final beyond = svc.scoreCandidate(_signal('x'), me, _user(), 5000, 1000);
      final edge = svc.scoreCandidate(_signal('x'), me, _user(), 1000, 1000);
      expect(beyond, closeTo(edge, 1e-9));
    });

    test('matching study styles beat opposite ones', () {
      final quietMe = _user(social: 0, temporal: 0);
      final same = svc.scoreCandidate(
          _signal('x'), quietMe, _user(social: 0, temporal: 0), 1000, 1000);
      final opposite = svc.scoreCandidate(
          _signal('x'), quietMe, _user(social: 1, temporal: 1), 1000, 1000);
      expect(same, closeTo(0.05, 1e-9));
      expect(opposite, closeTo(0.0, 1e-9));
    });

    test('a zero radius does not divide by zero', () {
      final s = svc.scoreCandidate(_signal('x'), me, _user(), 0, 0);
      expect(s.isFinite, isTrue);
    });

    test('score is always within 0..1', () {
      for (final d in [0.0, 10.0, 999.0, 1e6]) {
        final s = svc.scoreCandidate(
            _signal('MATH 2413 calc'),
            me,
            _user(
                classes: ['MATH 2413', 'Calculus'],
                tutor: true,
                intent: 'math'),
            d,
            1000);
        expect(s, inInclusiveRange(0.0, 1.0));
      }
    });
  });
}
