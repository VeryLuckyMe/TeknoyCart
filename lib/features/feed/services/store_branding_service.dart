import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:teknoycart/features/auth/services/avatar_service.dart';

/// Which store image is being changed.
enum StoreImageKind {
  logo('logo_url', 'logo'),
  banner('banner_url', 'banner');

  const StoreImageKind(this.column, this.filePrefix);

  /// Column in public.store_profiles.
  final String column;

  /// Start of the file name in storage, so old files of one kind can be
  /// cleaned up without touching the other kind.
  final String filePrefix;
}

/// A seller's store logo, banner and description (SRS FR-04).
class StoreBranding {
  const StoreBranding({this.storeName, this.description, this.logoUrl, this.bannerUrl});

  final String? storeName;
  final String? description;
  final String? logoUrl;
  final String? bannerUrl;

  static String? _clean(Object? v) {
    final s = (v as String?)?.trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  factory StoreBranding.fromRow(Map<String, dynamic>? row) {
    if (row == null) return const StoreBranding();
    return StoreBranding(
      storeName: _clean(row['store_name']),
      description: _clean(row['description']),
      logoUrl: _clean(row['logo_url']),
      bannerUrl: _clean(row['banner_url']),
    );
  }
}

/// Uploads store images to the `store-images` bucket under `<seller_id>/`,
/// the only folder the storage policies let the seller write to
/// (db/migration_v24_store_branding.sql), and saves them on store_profiles.
class StoreBrandingService {
  StoreBrandingService(this._client);

  final SupabaseClient _client;

  static const String bucket = 'store-images';

  /// Matches the bucket's file_size_limit.
  static const int maxBytes = 2 * 1024 * 1024;

  /// The app's limit; the database allows up to 1000.
  static const int maxDescriptionLength = 300;

  static const String _columns = 'store_name, description, logo_url, banner_url';

  /// Storage path inside the seller's own folder. A new name per upload means
  /// the public URL changes, so cached copies of the old image are not shown.
  static String storagePathFor(
    String sellerId,
    StoreImageKind kind,
    String contentType,
    DateTime now,
  ) {
    final ext = switch (contentType) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    return '$sellerId/${kind.filePrefix}_${now.millisecondsSinceEpoch}.$ext';
  }

  /// Loads a store's branding. Works for any storefront, signed in or not.
  Future<StoreBranding> load(String sellerId) async {
    final row = await _client
        .from('store_profiles')
        .select(_columns)
        .eq('seller_id', sellerId)
        .maybeSingle();
    return StoreBranding.fromRow(row);
  }

  String _requireUserId() {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('Sign in again to edit your store.');
    }
    return userId;
  }

  /// Saves [values] on the seller's own store_profiles row, creating it if
  /// needed. Throws if nothing was saved.
  Future<void> _saveOwnRow(String userId, Map<String, dynamic> values) async {
    final saved = await _client
        .from('store_profiles')
        .upsert({'seller_id': userId, ...values}, onConflict: 'seller_id')
        .select('seller_id');
    // A blocked write changes 0 rows without an error.
    if (saved.isEmpty) {
      throw StateError('Your store could not be saved. Please try again.');
    }
  }

  /// Uploads [file] as the store's logo or banner and returns its public URL.
  Future<String> uploadImage(XFile file, StoreImageKind kind) async {
    final userId = _requireUserId();

    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes) {
      throw ArgumentError('That picture is too large. Choose one under 2 MB.');
    }

    final contentType = AvatarService.contentTypeFor(file.name);
    final path = storagePathFor(userId, kind, contentType, DateTime.now());
    final storage = _client.storage.from(bucket);

    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: contentType, upsert: false),
    );
    final url = storage.getPublicUrl(path);

    try {
      await _saveOwnRow(userId, {kind.column: url});
    } catch (_) {
      await _removeQuietly([path]);
      rethrow;
    }

    await _deleteOlder(userId, kind, keep: path);
    return url;
  }

  /// Saves the store description. An empty description clears it.
  Future<void> saveDescription(String description) async {
    final userId = _requireUserId();
    final trimmed = description.trim();
    if (trimmed.length > maxDescriptionLength) {
      throw ArgumentError(
          'Keep the description under $maxDescriptionLength characters.');
    }
    await _saveOwnRow(userId, {'description': trimmed.isEmpty ? null : trimmed});
  }

  /// Old images of the same kind are no longer referenced; remove them.
  /// Failure here must not fail the upload.
  Future<void> _deleteOlder(String userId, StoreImageKind kind,
      {required String keep}) async {
    try {
      final files = await _client.storage.from(bucket).list(path: userId);
      final stale = files
          .where((f) => f.name.startsWith('${kind.filePrefix}_'))
          .map((f) => '$userId/${f.name}')
          .where((p) => p != keep)
          .toList();
      await _removeQuietly(stale);
    } catch (e) {
      debugPrint('STORE_IMAGE_CLEANUP: $e');
    }
  }

  Future<void> _removeQuietly(List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      await _client.storage.from(bucket).remove(paths);
    } catch (e) {
      debugPrint('STORE_IMAGE_REMOVE: $e');
    }
  }
}
