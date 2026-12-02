import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:teknoycart/features/auth/models/profile.dart';
import 'package:teknoycart/features/auth/services/auth_service.dart';
import 'package:teknoycart/features/chat/services/presence_service.dart';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:teknoycart/core/supabase_client.dart';

/// Provider exposing the single instance of AuthService.
final authServiceProvider = Provider<AuthService>((ref) {
  final service = AuthService();
  ref.onDispose(() => service.dispose());
  return service;
});

final authStateProvider = Provider<AsyncValue<Profile?>>((ref) {
  return ref.watch(authNotifierProvider);
});

class AuthNotifier extends StateNotifier<AsyncValue<Profile?>> {
  final AuthService _authService;
  StreamSubscription<Profile?>? _authSubscription;
  RealtimeChannel? _verifChannel;

  AuthNotifier(this._authService) : super(const AsyncValue.data(null)) {
    // Sync initial state
    final existingUser = _authService.currentUser;
    state = AsyncValue.data(existingUser);
    if (existingUser != null) {
      PresenceService.instance.startHeartbeat(existingUser.id);
      _subscribeToVerificationChanges(existingUser.id);
      _authService.getEnrichedProfile(existingUser).then(_applyEnriched);
    }

    // Auto-sync state and manage heartbeat for all auth changes (including auto-login / session restore)
    _authSubscription = _authService.authStateChanges.listen((user) async {
      if (user != null) {
        final seed = _preserveEnrichedSameUser(user, state.valueOrNull);
        state = AsyncValue.data(seed);
        PresenceService.instance.startHeartbeat(user.id);
        _subscribeToVerificationChanges(user.id);
        final enriched = await _authService.getEnrichedProfile(seed);
        _applyEnriched(enriched);
      } else {
        _verifChannel?.unsubscribe();
        _verifChannel = null;
        state = const AsyncValue.data(null);
        PresenceService.instance.stopHeartbeat();
      }
    });
  }

  /// Preserves already-enriched database fields for the same user when an auth
  /// stream event (e.g. token refresh) emits un-enriched auth metadata.
  Profile _preserveEnrichedSameUser(Profile incoming, Profile? previous) {
    if (previous == null || previous.id != incoming.id) return incoming;
    return incoming.copyWith(
      username: incoming.username.trim().isNotEmpty
          ? incoming.username
          : previous.username,
      email: incoming.email.trim().isNotEmpty ? incoming.email : previous.email,
      role: (previous.isSeller && !incoming.isSeller)
          ? previous.role
          : incoming.role,
      isSellerVerified: incoming.isSellerVerified || previous.isSellerVerified,
      department: incoming.department ?? previous.department,
      studentId: incoming.studentId ?? previous.studentId,
      contact: incoming.contact ?? previous.contact,
      gcashNumber: incoming.gcashNumber ?? previous.gcashNumber,
      sellerType: incoming.sellerType ?? previous.sellerType,
      storeName: incoming.storeName ?? previous.storeName,
      avatarUrl: incoming.avatarUrl ?? previous.avatarUrl,
    );
  }

  void _subscribeToVerificationChanges(String userId) {
    _verifChannel?.unsubscribe();
    try {
      _verifChannel = SupabaseConfig.client
          .channel('user_verif_$userId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'seller_verifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: userId,
            ),
            callback: (payload) {
              refreshProfile();
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('VERIF_REALTIME_ERROR: $e');
    }
  }

  /// Refreshes the user's role and verification status from the database.
  Future<void> refreshProfile() async {
    final current = state.valueOrNull ?? _authService.currentUser;
    if (current != null) {
      final enriched = await _authService.getEnrichedProfile(current);
      _applyEnriched(enriched);
    }
  }

  /// Applies a loaded profile only while that same user is still signed in.
  ///
  /// Profile loading is asynchronous. If the session ends meanwhile (sign-out,
  /// or an expired saved sign-in that the server refused to renew), writing
  /// the profile back would put the old user on screen while every request
  /// goes out signed out and is refused by row-level security.
  void _applyEnriched(Profile enriched) {
    if (!mounted) return;
    if (_authService.currentUser?.id != enriched.id) return;
    state = AsyncValue.data(enriched);
  }

  /// Sign in user with error handling and loading indicators.
  Future<void> login({required String email, required String password}) async {
    state = const AsyncLoading<Profile?>().copyWithPrevious(state);
    try {
      final user = await _authService.signIn(email: email, password: password);
      final enriched = await _authService.getEnrichedProfile(user);
      state = AsyncValue.data(enriched);
    } catch (e) {
      // Keep auth session state as unauthenticated (null) so root app remains on AuthGateView
      state = const AsyncValue.data(null);
      rethrow;
    }
  }

  /// Register user with error handling and loading indicators.
  Future<SignUpResult> register({
    required String email,
    required String username,
    required String password,
    required String role,
    required String studentId,
    String? department,
    String? storeName,
    String? sellerType,   // 'STUDENT' or 'ORG'
    String? orgContact,   // contact number for ORG sellers
  }) async {
    state = const AsyncLoading<Profile?>().copyWithPrevious(state);
    try {
      final result = await _authService.signUp(
        email: email,
        username: username,
        password: password,
        role: role,
        studentId: studentId,
        department: department,
        storeName: storeName,
        sellerType: sellerType,
        orgContact: orgContact,
      );
      state = const AsyncValue.data(null);
      return result;
    } catch (e) {
      // Keep auth session state as unauthenticated (null) so root app remains on AuthGateView
      state = const AsyncValue.data(null);
      rethrow;
    }
  }

  /// Logs out and resets user session state.
  Future<void> logout() async {
    state = const AsyncValue.loading();
    try {
      await _authService.signOut();
      state = const AsyncValue.data(null);
    } catch (e, stackTrace) {
      state = AsyncValue.error(e, stackTrace);
    }
  }

  /// Permanently deletes the user's account and resets state.
  Future<void> deleteAccount() async {
    state = const AsyncValue.loading();
    try {
      _verifChannel?.unsubscribe();
      _verifChannel = null;
      PresenceService.instance.stopHeartbeat();
      await _authService.deleteAccount();
      state = const AsyncValue.data(null);
    } catch (e, stackTrace) {
      state = AsyncValue.error(e, stackTrace);
      rethrow;
    }
  }

  @override
  void dispose() {
    _verifChannel?.unsubscribe();
    _authSubscription?.cancel();
    PresenceService.instance.stopHeartbeat();
    super.dispose();
  }
}

/// Global provider for AuthNotifier state management.
final authNotifierProvider = StateNotifierProvider<AuthNotifier, AsyncValue<Profile?>>((ref) {
  final service = ref.watch(authServiceProvider);
  return AuthNotifier(service);
});
