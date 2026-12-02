import 'dart:async';
import 'dart:io' show SocketException;

import 'package:supabase_flutter/supabase_flutter.dart';

/// Plain-language text for a failed list load, e.g. "load your purchases".
///
/// Never shows raw exception text: database errors carry table names, role
/// names and fix-it hints written for developers.
String loadErrorMessage(Object error, String what) {
  if (error is AuthException ||
      (error is PostgrestException &&
          (error.code == '42501' || error.code == 'PGRST301'))) {
    return 'Your session expired. Please log in again.';
  }
  if (error is TimeoutException || error is SocketException) {
    return 'Could not $what. Check your connection and try again.';
  }
  return 'Could not $what. Please try again in a moment.';
}
