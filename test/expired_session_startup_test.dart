import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:teknoycart/core/utils/load_error_message.dart';
import 'package:teknoycart/features/auth/models/profile.dart';
import 'package:teknoycart/features/auth/providers/auth_provider.dart';
import 'package:teknoycart/features/auth/services/auth_service.dart';
import 'package:teknoycart/features/auth/utils/startup_session.dart';

import 'support/test_harness.dart';

/// Regression tests for an expired saved sign-in at cold start.
///
/// A browser holding an old session opened straight into the home screens.
/// The background renewal was refused and Supabase signed out, but a profile
/// load that finished afterwards put the old user back on screen, so the
/// Orders tab queried as `anon` and showed a raw "permission denied" error.

Session _session({required bool expired}) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return Session(
    accessToken: 'not-a-jwt',
    tokenType: 'bearer',
    refreshToken: 'refresh',
    user: const User(
      id: 'u-1',
      appMetadata: {},
      userMetadata: {},
      aud: 'authenticated',
      createdAt: '2026-01-01T00:00:00Z',
    ),
  )..expiresAt = expired ? now - 3600 : now + 3600;
}

Profile _profile(String id) => Profile(
      id: id,
      username: 'buyer',
      email: 'buyer@cit.edu',
      role: 'BUYER',
      isSellerVerified: false,
      createdAt: DateTime(2026),
    );

/// Auth service whose profile load waits until the test releases it.
class _SlowEnrichAuthService extends AuthService {
  _SlowEnrichAuthService(this._current);

  Profile? _current;
  final controller = StreamController<Profile?>.broadcast();
  final enrichGate = Completer<void>();

  @override
  Profile? get currentUser => _current;

  @override
  Stream<Profile?> get authStateChanges => controller.stream;

  @override
  Future<Profile> getEnrichedProfile(Profile user) async {
    await enrichGate.future;
    return user.copyWith(username: 'Enriched Name');
  }

  void signOutInBackground() {
    _current = null;
    controller.add(null);
  }

  @override
  void dispose() {
    controller.close();
  }
}

void main() {
  setUpAll(() async {
    await TestHarness.setUpAllEnvironment();
  });

  group('hasUsableStartupSession', () {
    test('no saved session goes to login', () async {
      expect(
        await hasUsableStartupSession(
          session: null,
          refresh: () async => fail('must not refresh'),
        ),
        isFalse,
      );
    });

    test('a valid session opens the app without a renewal call', () async {
      expect(
        await hasUsableStartupSession(
          session: _session(expired: false),
          refresh: () async => fail('must not refresh'),
        ),
        isTrue,
      );
    });

    test('an expired session that renews opens the app', () async {
      expect(
        await hasUsableStartupSession(
          session: _session(expired: true),
          refresh: () async => _session(expired: false),
        ),
        isTrue,
      );
    });

    test('an expired session the server refuses goes to login', () async {
      expect(
        await hasUsableStartupSession(
          session: _session(expired: true),
          refresh: () async => throw const AuthApiException(
            'Invalid Refresh Token: Refresh Token Not Found',
            statusCode: '400',
            code: 'refresh_token_not_found',
          ),
        ),
        isFalse,
      );
    });

    test('offline renewal keeps the user signed in', () async {
      expect(
        await hasUsableStartupSession(
          session: _session(expired: true),
          refresh: () async => throw AuthRetryableFetchException(),
        ),
        isTrue,
      );
    });

    test('a renewal that hangs does not trap the splash screen', () async {
      expect(
        await hasUsableStartupSession(
          session: _session(expired: true),
          refresh: () => Completer<Session?>().future,
          timeout: const Duration(milliseconds: 10),
        ),
        isTrue,
      );
    });
  });

  group('AuthNotifier', () {
    test('a profile load finishing after sign-out does not bring the user back',
        () async {
      final service = _SlowEnrichAuthService(_profile('u-1'));
      final container = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(service)],
      );
      addTearDown(container.dispose);

      expect(container.read(authStateProvider).valueOrNull?.id, 'u-1');

      // The refused renewal signs out while the profile is still loading.
      service.signOutInBackground();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(authStateProvider).valueOrNull, isNull);

      service.enrichGate.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(authStateProvider).valueOrNull, isNull);
    });

    test('a profile load for the signed-in user is still applied', () async {
      final service = _SlowEnrichAuthService(_profile('u-1'));
      final container = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(service)],
      );
      addTearDown(container.dispose);

      container.read(authStateProvider);
      service.enrichGate.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(authStateProvider).valueOrNull?.username,
        'Enriched Name',
      );
    });
  });

  group('loadErrorMessage', () {
    test('a signed-out database refusal reads as an expired session', () {
      const error = PostgrestException(
        message: 'permission denied for table orders',
        code: '42501',
        hint: 'Grant the required privileges to the current role with: '
            'GRANT SELECT ON public.orders TO anon;',
      );
      final text = loadErrorMessage(error, 'load your purchases');
      expect(text, 'Your session expired. Please log in again.');
      expect(text, isNot(contains('anon')));
      expect(text, isNot(contains('orders')));
    });

    test('other failures never show raw exception text', () {
      final text = loadErrorMessage(
        Exception('PostgrestException(secret internals)'),
        'load incoming orders',
      );
      expect(text, 'Could not load incoming orders. Please try again in a moment.');
    });

    test('timeouts point at the connection', () {
      expect(
        loadErrorMessage(TimeoutException('slow'), 'load your purchases'),
        'Could not load your purchases. Check your connection and try again.',
      );
    });
  });
}
