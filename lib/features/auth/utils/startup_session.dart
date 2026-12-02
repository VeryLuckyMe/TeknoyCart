import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Decides at cold start whether the saved sign-in may open the signed-in
/// screens.
///
/// Supabase restores a saved session from storage even when its access token
/// has expired, and renews it in the background. If the renewal is refused
/// (the refresh token is old, revoked or already used) the app would already
/// be on the home screens, and every request would go out signed out. So an
/// expired session is renewed first:
///
/// * no session → `false` (login screen);
/// * a session that has not expired → `true`;
/// * expired and renewed → `true`;
/// * expired and the server refused the renewal → `false`; Supabase has
///   already cleared the session, so the login screen is correct;
/// * expired and the renewal could not reach the server (offline, timeout) →
///   `true`, keeping the old behaviour: Supabase retries on its own and the
///   user is not signed out just for being offline.
Future<bool> hasUsableStartupSession({
  required Session? session,
  required Future<Session?> Function() refresh,
  Duration timeout = const Duration(seconds: 8),
}) async {
  if (session == null) return false;
  if (!session.isExpired) return true;
  try {
    final renewed = await refresh().timeout(timeout);
    return renewed != null;
  } on AuthRetryableFetchException {
    return true;
  } on TimeoutException {
    return true;
  } on AuthException {
    return false;
  } catch (_) {
    // Anything unexpected keeps the old behaviour rather than trapping the
    // splash screen.
    return true;
  }
}
