import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:teknoycart/core/models/product.dart';
import 'package:teknoycart/features/feed/providers/product_provider.dart';

/// FR-09 / TC-09: the feed fetches products 20 at a time instead of the whole
/// catalog in one request.
void main() {
  const pageSize = ProductListNotifier.pageSize;

  Map<String, dynamic> row(int i) => {
        'product_id': 'p-${i.toString().padLeft(3, '0')}',
        'name': 'Product $i',
        'description': '',
        'base_price': 100 + i,
        'status': 'ACTIVE',
        'is_preorder_enabled': false,
        'category_id': 1,
        'category_attributes': null,
        'seller_id': 'seller-1',
        'created_at': DateTime.utc(2026, 11, 1).toIso8601String(),
        'users': {
          'full_name': 'Seller',
          'role': 'SELLER',
          'is_seller_verified': true,
          'store_profiles': {'store_name': 'Store'},
        },
        'product_images': const [],
        'product_variants': const [],
      };

  /// Serves `total` fake products, honouring PostgREST offset/limit params.
  /// Records each requested window so tests can assert the page sizes.
  ({SupabaseClient client, List<(int, int)> windows}) fakeCatalog(
    int total, {
    Completer<void>? holdSecondPage,
  }) {
    final windows = <(int, int)>[];
    final all = [for (var i = 0; i < total; i++) row(i)];
    final client = SupabaseClient(
      'https://example.supabase.co',
      'anon-key',
      httpClient: MockClient((request) async {
        final q = request.url.queryParameters;
        final offset = int.parse(q['offset'] ?? '0');
        final limit = int.parse(q['limit'] ?? '$total');
        windows.add((offset, limit));
        if (offset > 0 && holdSecondPage != null) await holdSecondPage.future;
        final page = all.skip(offset).take(limit).toList();
        return http.Response(jsonEncode(page), 200,
            request: request,
            headers: {'content-type': 'application/json'});
      }),
    );
    return (client: client, windows: windows);
  }

  Future<List<Product>> settle(ProductListNotifier n) async {
    for (var i = 0; i < 50 && n.state is! AsyncData; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return n.state.value!;
  }

  test('first load fetches only one page of 20', () async {
    final fake = fakeCatalog(45);
    final hasMoreChanges = <bool>[];
    final notifier = ProductListNotifier(ProductCacheService(), fake.client,
        onHasMoreChanged: hasMoreChanges.add);
    addTearDown(notifier.dispose);

    final products = await settle(notifier);

    expect(products, hasLength(pageSize));
    expect(fake.windows, [(0, pageSize)]);
    expect(notifier.hasMore, isTrue);
    expect(hasMoreChanges, [true]);
  });

  test('loadMore appends the next page in order', () async {
    final fake = fakeCatalog(45);
    final notifier = ProductListNotifier(ProductCacheService(), fake.client);
    addTearDown(notifier.dispose);
    await settle(notifier);

    await notifier.loadMore();

    final ids = notifier.state.value!.map((p) => p.id).toList();
    expect(ids, hasLength(40));
    expect(ids.first, 'p-000');
    expect(ids.last, 'p-039');
    expect(fake.windows.last, (pageSize, pageSize));
    expect(notifier.hasMore, isTrue);
  });

  test('a short last page ends pagination', () async {
    final fake = fakeCatalog(45);
    final notifier = ProductListNotifier(ProductCacheService(), fake.client);
    addTearDown(notifier.dispose);
    await settle(notifier);

    await notifier.loadAll();

    expect(notifier.state.value, hasLength(45));
    expect(notifier.hasMore, isFalse);
    expect(fake.windows, [(0, 20), (20, 20), (40, 20)]);

    // Nothing left: further calls make no requests.
    await notifier.loadMore();
    expect(fake.windows, hasLength(3));
  });

  test('a catalog smaller than one page never reports more', () async {
    final fake = fakeCatalog(7);
    final notifier = ProductListNotifier(ProductCacheService(), fake.client);
    addTearDown(notifier.dispose);

    expect(await settle(notifier), hasLength(7));
    expect(notifier.hasMore, isFalse);
  });

  test('concurrent loadMore calls share one request', () async {
    final hold = Completer<void>();
    final fake = fakeCatalog(45, holdSecondPage: hold);
    final notifier = ProductListNotifier(ProductCacheService(), fake.client);
    addTearDown(notifier.dispose);
    await settle(notifier);

    final a = notifier.loadMore();
    final b = notifier.loadMore();
    hold.complete();
    await Future.wait([a, b]);

    expect(fake.windows.where((w) => w.$1 == pageSize), hasLength(1));
    expect(notifier.state.value, hasLength(40));
  });

  test('refresh goes back to the first page', () async {
    final fake = fakeCatalog(45);
    final notifier = ProductListNotifier(ProductCacheService(), fake.client);
    addTearDown(notifier.dispose);
    await settle(notifier);
    await notifier.loadAll();

    await notifier.refresh();

    expect(notifier.state.value, hasLength(pageSize));
    expect(fake.windows.last, (0, pageSize));
    expect(notifier.hasMore, isTrue);
  });
}
