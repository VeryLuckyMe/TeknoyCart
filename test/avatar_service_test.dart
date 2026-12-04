import 'package:flutter_test/flutter_test.dart';
import 'package:teknoycart/features/auth/services/avatar_service.dart';

void main() {
  group('AvatarService.contentTypeFor', () {
    test('maps png and webp, case-insensitively', () {
      expect(AvatarService.contentTypeFor('me.PNG'), 'image/png');
      expect(AvatarService.contentTypeFor('me.webp'), 'image/webp');
    });

    test('defaults to jpeg for jpg and unknown names', () {
      expect(AvatarService.contentTypeFor('me.jpg'), 'image/jpeg');
      expect(AvatarService.contentTypeFor('me.jpeg'), 'image/jpeg');
      expect(AvatarService.contentTypeFor('image_picker_123'), 'image/jpeg');
    });
  });

  group('AvatarService.storagePathFor', () {
    const uid = '3f2b6c1e-0000-4000-8000-000000000001';
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

    test('puts the file in the user folder, which the storage policy requires', () {
      final path = AvatarService.storagePathFor(uid, 'image/jpeg', now);
      expect(path.split('/').first, uid);
      expect(path, '$uid/avatar_1700000000000.jpg');
    });

    test('extension follows the content type', () {
      expect(AvatarService.storagePathFor(uid, 'image/png', now), endsWith('.png'));
      expect(AvatarService.storagePathFor(uid, 'image/webp', now), endsWith('.webp'));
    });

    test('file name passes the users_avatar_url_own_bucket check pattern', () {
      final path = AvatarService.storagePathFor(uid, 'image/jpeg', now);
      final url = 'https://chmtvasbhkbrvydbajnd.supabase.co/storage/v1/object/public/avatars/$path';
      final pattern = RegExp(
        '^https://[a-z0-9-]+\\.supabase\\.co/storage/v1/object/public/avatars/$uid/[A-Za-z0-9_.-]+\$',
      );
      expect(pattern.hasMatch(url), isTrue);
    });
  });
}
