import 'package:flutter_test/flutter_test.dart';
import 'package:teknoycart/features/feed/services/store_branding_service.dart';

void main() {
  const uid = '3f2b6c1e-0000-4000-8000-000000000001';
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  group('StoreBrandingService.storagePathFor', () {
    test('puts the file in the seller folder, which the storage policy requires', () {
      final path = StoreBrandingService.storagePathFor(
          uid, StoreImageKind.logo, 'image/jpeg', now);
      expect(path.split('/').first, uid);
      expect(path, '$uid/logo_1700000000000.jpg');
    });

    test('banner and logo files have different prefixes', () {
      expect(
        StoreBrandingService.storagePathFor(uid, StoreImageKind.banner, 'image/png', now),
        '$uid/banner_1700000000000.png',
      );
    });

    test('file URL passes the store_profiles own-bucket check pattern', () {
      final path = StoreBrandingService.storagePathFor(
          uid, StoreImageKind.banner, 'image/webp', now);
      final url =
          'https://chmtvasbhkbrvydbajnd.supabase.co/storage/v1/object/public/store-images/$path';
      final pattern = RegExp(
        '^https://[a-z0-9-]+\\.supabase\\.co/storage/v1/object/public/store-images/$uid/[A-Za-z0-9_.-]+\$',
      );
      expect(pattern.hasMatch(url), isTrue);
    });
  });

  group('StoreBranding.fromRow', () {
    test('missing row gives empty branding', () {
      final b = StoreBranding.fromRow(null);
      expect(b.storeName, isNull);
      expect(b.logoUrl, isNull);
      expect(b.bannerUrl, isNull);
      expect(b.description, isNull);
    });

    test('blank values are treated as not set', () {
      final b = StoreBranding.fromRow({
        'store_name': '  ',
        'description': '',
        'logo_url': null,
        'banner_url': ' https://x.supabase.co/a.jpg ',
      });
      expect(b.storeName, isNull);
      expect(b.description, isNull);
      expect(b.logoUrl, isNull);
      expect(b.bannerUrl, 'https://x.supabase.co/a.jpg');
    });
  });

  test('columns match the migration', () {
    expect(StoreImageKind.logo.column, 'logo_url');
    expect(StoreImageKind.banner.column, 'banner_url');
  });
}
