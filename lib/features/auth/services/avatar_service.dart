import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Uploads and saves the signed-in user's profile picture (SRS FR-04).
///
/// Files go to the `avatars` bucket under `<user_id>/`, which is the only
/// folder the storage policies let the user write to
/// (db/migration_v23_profile_avatars.sql). The public URL is saved to
/// `public.users.avatar_url`, so other signed-in users can see it through
/// `public_profiles`, and to auth metadata, so the profile updates at once.
class AvatarService {
  AvatarService(this._client);

  final SupabaseClient _client;

  static const String bucket = 'avatars';

  /// Matches the bucket's file_size_limit.
  static const int maxBytes = 2 * 1024 * 1024;

  /// Content type for an upload, from the picked file's name.
  /// Only types the bucket accepts; anything else is sent as JPEG, which is
  /// what image_picker produces when it re-encodes with imageQuality.
  static String contentTypeFor(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  /// Storage path inside the user's own folder. A new name per upload means
  /// the public URL changes, so cached copies of the old picture are not shown.
  static String storagePathFor(String userId, String contentType, DateTime now) {
    final ext = switch (contentType) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    return '$userId/avatar_${now.millisecondsSinceEpoch}.$ext';
  }

  /// Uploads [file] and returns its public URL.
  Future<String> uploadAvatar(XFile file) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('Sign in again to change your profile picture.');
    }

    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes) {
      throw ArgumentError('That picture is too large. Choose one under 2 MB.');
    }

    final contentType = contentTypeFor(file.name);
    final path = storagePathFor(userId, contentType, DateTime.now());
    final storage = _client.storage.from(bucket);

    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: contentType, upsert: false),
    );
    final url = storage.getPublicUrl(path);

    final updated = await _client
        .from('users')
        .update({'avatar_url': url})
        .eq('user_id', userId)
        .select('user_id');
    // A blocked update changes 0 rows without an error.
    if (updated.isEmpty) {
      await _removeQuietly([path]);
      throw StateError('Your profile picture could not be saved. Please try again.');
    }

    await _client.auth.updateUser(UserAttributes(data: {'avatar_url': url}));

    await _deleteOlderAvatars(userId, keep: path);
    return url;
  }

  /// Old pictures are no longer referenced; remove them so storage only
  /// holds the current one. Failure here must not fail the upload.
  Future<void> _deleteOlderAvatars(String userId, {required String keep}) async {
    try {
      final files = await _client.storage.from(bucket).list(path: userId);
      final stale = files
          .map((f) => '$userId/${f.name}')
          .where((p) => p != keep)
          .toList();
      await _removeQuietly(stale);
    } catch (e) {
      debugPrint('AVATAR_CLEANUP: $e');
    }
  }

  Future<void> _removeQuietly(List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      await _client.storage.from(bucket).remove(paths);
    } catch (e) {
      debugPrint('AVATAR_REMOVE: $e');
    }
  }
}
