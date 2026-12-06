import 'package:teknoycart/core/providers/order_badge_provider.dart';
import 'package:teknoycart/core/providers/notification_provider.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:teknoycart/core/widgets/image_placeholder.dart';
import 'package:teknoycart/core/supabase_client.dart';
import 'package:teknoycart/core/theme.dart';
import 'package:teknoycart/core/utils/order_ui_helper.dart';
import 'package:teknoycart/core/utils/load_error_message.dart';
import 'package:teknoycart/core/models/product.dart';
import 'package:teknoycart/features/auth/providers/auth_provider.dart';
import 'package:teknoycart/features/chat/providers/chat_provider.dart';
import 'package:teknoycart/features/chat/views/chat_view.dart';
import 'package:teknoycart/features/checkout/views/order_detail_view.dart';
import 'package:teknoycart/features/checkout/views/widgets/order_status_stepper.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:teknoycart/core/services/secure_token_service.dart';
import 'package:teknoycart/core/config/api_config.dart';

/// Orders Hub — unified view for buyers ("My Purchases") and sellers ("Incoming Orders").
/// Refactored to eliminate nested box containers, introducing fluid status filter chips,
/// a procedural 3D Campus Parcel empty state, and modern card typography.
class OrderHistoryView extends ConsumerStatefulWidget {
  final bool embedded;
  final void Function(int tabIndex)? onNavigateTab;

  const OrderHistoryView({
    super.key,
    this.embedded = false,
    this.onNavigateTab,
  });

  /// Clears cached buyer/seller order lists after checkout or order mutations.
  static void invalidateCache() {
    _OrderHistoryViewState.invalidateCache();
  }

  @override
  ConsumerState<OrderHistoryView> createState() => _OrderHistoryViewState();
}

class _OrderHistoryViewState extends ConsumerState<OrderHistoryView>
    with SingleTickerProviderStateMixin {
  TabController? _tabController;
  static List<Map<String, dynamic>>? _cachedBuyerOrders;
  static String? _cachedBuyerUserId;
  static List<Map<String, dynamic>>? _cachedSellerOrders;
  static String? _cachedSellerUserId;

  static void invalidateCache() {
    _cachedBuyerOrders = null;
    _cachedBuyerUserId = null;
    _cachedSellerOrders = null;
    _cachedSellerUserId = null;
  }

  bool _isLoadingBuyer = true;
  bool _isLoadingSeller = false;
  List<Map<String, dynamic>> _buyerOrders = [];
  List<Map<String, dynamic>> _sellerOrders = [];
  bool _isSeller = false;

  String _selectedBuyerFilter = 'All';
  String _selectedSellerFilter = 'All';

  @override
  void initState() {
    super.initState();
    _fetchBuyerOrders();
    _resolveUserRole();
    WidgetsBinding.instance.addPostFrameCallback((_) => _markVisibleListSeen());
  }

  /// Embedded in the main shell, this view stays alive offstage, so a list
  /// only counts as seen while the Orders tab is the one on screen.
  bool get _onScreen => !widget.embedded || ref.read(ordersTabVisibleProvider);

  OrderList get _visibleList =>
      (_isSeller && (_tabController?.index ?? 0) == 1) ? OrderList.incoming : OrderList.purchases;

  Future<void> _markVisibleListSeen() async {
    if (!mounted || !_onScreen) return;
    final confirmed = await ref.read(orderBadgeProvider.notifier).markSeen(_visibleList);
    // The server also marked this list's order alerts read: sync the bell.
    if (confirmed && mounted) ref.read(notificationProvider.notifier).refresh();
  }

  void _onOrdersTabChanged() {
    if (_tabController?.indexIsChanging ?? true) return;
    _markVisibleListSeen();
  }

  Future<void> _resolveUserRole() async {
    final user = ref.read(authStateProvider).valueOrNull;
    if (user != null) {
      if (user.isSeller) {
        _initSellerMode();
      }
      return;
    }

    // Defensive check on Supabase auth user metadata (must be SELLER and is_seller_verified == true)
    final metaRole = SupabaseConfig.client.auth.currentUser?.userMetadata?['role'] as String?;
    final metaVerified = SupabaseConfig.client.auth.currentUser?.userMetadata?['is_seller_verified'] as bool? ?? false;
    if (metaRole != null && metaRole.toUpperCase() == 'SELLER' && metaVerified) {
      _initSellerMode();
      return;
    }

    // Direct database verification check in 'users' table (must be SELLER and is_seller_verified == true)
    final targetUserId = user?.id ?? SupabaseConfig.client.auth.currentUser?.id;
    if (targetUserId != null) {
      try {
        final res = await SupabaseConfig.client
            .from('users')
            .select('role, is_seller_verified')
            .eq('user_id', targetUserId)
            .maybeSingle();
        final role = res?['role']?.toString().toUpperCase();
        final isVerified = res?['is_seller_verified'] == true;
        if (role == 'SELLER' && isVerified) {
          _initSellerMode();
        }
      } catch (_) {}
    }
  }

  void _initSellerMode() {
    if (!mounted) return;
    setState(() {
      _isSeller = true;
      _tabController = TabController(length: 2, vsync: this)
        ..addListener(_onOrdersTabChanged);
    });
    _fetchSellerOrders();
  }

  @override
  void dispose() {
    _tabController?.removeListener(_onOrdersTabChanged);
    _tabController?.dispose();
    super.dispose();
  }

  Future<void> _fetchBuyerOrders({bool forceRefresh = false}) async {
    final user = ref.read(authStateProvider).valueOrNull;
    if (user == null) {
      setState(() => _isLoadingBuyer = false);
      return;
    }

    // Instant zero-latency render from memory cache, then always background-refresh
    if (!forceRefresh && _cachedBuyerOrders != null && _cachedBuyerUserId == user.id) {
      setState(() {
        _buyerOrders = _cachedBuyerOrders!;
        _isLoadingBuyer = false;
      });
    }

    setState(() => _isLoadingBuyer = _buyerOrders.isEmpty);
    try {
      final response = await SupabaseConfig.client
          .from('orders')
          .select('''
            order_id,
            total_amount,
            status,
            quantity,
            created_at,
            pickup_location,
            pickup_day,
            pickup_time,
            payment_method,
            buyer_id,
            seller_id,
            is_preorder,
            paymongo_checkout_session_id,
            payment_expires_at,
            amount_centavos,
            product_variants (
              variant_id,
              inventory (
                stock_qty
              ),
              products (
                product_id,
                name,
                base_price,
                is_preorder_enabled,
                product_images (
                  image_url,
                  is_primary
                )
              )
            )
          ''')
          .eq('buyer_id', user.id)
          .order('created_at', ascending: false);

      final orderList = (response as List<dynamic>).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      // Collect seller IDs for batch user lookup
      final sellerIds = orderList
          .map((o) => o['seller_id'] as String?)
          .where((id) => id != null && id.isNotEmpty)
          .cast<String>()
          .toSet()
          .toList();

      final Map<String, Map<String, dynamic>> sellerMap = {};
      if (sellerIds.isNotEmpty) {
        try {
          final usersRes = await SupabaseConfig.client
              .from('public_profiles')
              .select('user_id, full_name')
              .filter('user_id', 'in', sellerIds);
          for (final u in (usersRes as List)) {
            sellerMap[u['user_id']] = Map<String, dynamic>.from(u as Map);
          }
        } catch (_) {}
      }

      // Collect seller IDs to check store names (prefer store_profiles, fallback to sellers)
      final Map<String, String> storeMap = {};
      if (sellerIds.isNotEmpty) {
        try {
          final storeProfRes = await SupabaseConfig.client
              .from('store_profiles')
              .select('seller_id, store_name')
              .filter('seller_id', 'in', sellerIds);
          for (final sp in (storeProfRes as List)) {
            final name = (sp['store_name'] as String?)?.trim() ?? '';
            if (name.isNotEmpty) {
              storeMap[sp['seller_id']] = name;
            }
          }
        } catch (_) {}

        try {
          final sellersRes = await SupabaseConfig.client
              .from('sellers')
              .select('seller_id, store_name')
              .filter('seller_id', 'in', sellerIds);
          for (final s in (sellersRes as List)) {
            final sid = s['seller_id'] as String?;
            final name = (s['store_name'] as String?)?.trim() ?? '';
            if (sid != null && name.isNotEmpty && !storeMap.containsKey(sid)) {
              storeMap[sid] = name;
            }
          }
        } catch (_) {}
      }

      final enriched = <Map<String, dynamic>>[];
      for (final o in orderList) {
        final sid = o['seller_id'] as String?;
        final seller = sid != null ? sellerMap[sid] : null;
        final storeName = sid != null ? storeMap[sid] : null;

        o['seller_name'] = (storeName != null && storeName.isNotEmpty)
            ? storeName
            : (seller?['full_name'] ?? 'Seller');
        // Counterparty contact RPC is post-demo (D12); the order detail UI
        // already handles a missing contact.
        o['seller_contact'] = null;
        enriched.add(o);
      }

      setState(() {
        _buyerOrders = enriched;
        _isLoadingBuyer = false;
      });
      _cachedBuyerOrders = enriched;
      _cachedBuyerUserId = user.id;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(loadErrorMessage(e, 'load your purchases'))),
        );
      }
      setState(() => _isLoadingBuyer = false);
    }
  }

  Future<void> _fetchSellerOrders({bool forceRefresh = false}) async {
    final user = ref.read(authStateProvider).valueOrNull;
    if (user == null) {
      setState(() => _isLoadingSeller = false);
      return;
    }

    if (!forceRefresh && _cachedSellerOrders != null && _cachedSellerUserId == user.id) {
      setState(() {
        _sellerOrders = _cachedSellerOrders!;
        _isLoadingSeller = false;
      });
    }

    setState(() => _isLoadingSeller = _sellerOrders.isEmpty);
    try {
      final response = await SupabaseConfig.client
          .from('orders')
          .select('''
            order_id,
            total_amount,
            status,
            quantity,
            created_at,
            pickup_location,
            pickup_day,
            pickup_time,
            payment_method,
            buyer_id,
            seller_id,
            is_preorder,
            paymongo_checkout_session_id,
            payment_expires_at,
            amount_centavos,
            product_variants (
              variant_id,
              inventory (
                stock_qty
              ),
              products (
                product_id,
                name,
                base_price,
                is_preorder_enabled,
                product_images (
                  image_url,
                  is_primary
                )
              )
            )
          ''')
          .eq('seller_id', user.id)
          .order('created_at', ascending: false);

      final orderList = (response as List<dynamic>).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      // Collect buyer IDs for batch user lookup
      final buyerIds = orderList
          .map((o) => o['buyer_id'] as String?)
          .where((id) => id != null && id.isNotEmpty)
          .cast<String>()
          .toSet()
          .toList();

      final Map<String, Map<String, dynamic>> buyerMap = {};
      if (buyerIds.isNotEmpty) {
        try {
          final usersRes = await SupabaseConfig.client
              .from('public_profiles')
              .select('user_id, full_name')
              .filter('user_id', 'in', buyerIds);
          for (final u in (usersRes as List)) {
            buyerMap[u['user_id']] = Map<String, dynamic>.from(u as Map);
          }
        } catch (_) {}
      }

      final enriched = <Map<String, dynamic>>[];
      for (final o in orderList) {
        final bid = o['buyer_id'] as String?;
        final buyer = bid != null ? buyerMap[bid] : null;

        o['buyer_name'] = buyer?['full_name'] ?? 'Buyer';
        o['buyer_contact'] = null;
        enriched.add(o);
      }

      setState(() {
        _sellerOrders = enriched;
        _isLoadingSeller = false;
      });
      _cachedSellerOrders = enriched;
      _cachedSellerUserId = user.id;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(loadErrorMessage(e, 'load incoming orders'))),
        );
      }
      setState(() => _isLoadingSeller = false);
    }
  }

  Future<void> _acceptOrder(String orderId) async {
    try {
      bool rpcSucceeded = false;
      try {
        final rpcRes = await SupabaseConfig.client.rpc(
          'accept_order_as_seller',
          params: {'p_order_id': orderId},
        );
        if (rpcRes is Map && rpcRes['success'] == true) {
          rpcSucceeded = true;
        }
      } catch (rpcErr) {
        debugPrint('accept_order_as_seller RPC attempt: $rpcErr');
      }

      if (!rpcSucceeded) {
        final token = await SecureTokenService.getBearerToken();
        final url = Uri.parse('${ApiConfig.ordersUrl}/$orderId/accept');
        final response = await http.post(
          url,
          headers: {
            'Content-Type': 'application/json',
            if (token != null) 'Authorization': 'Bearer $token',
          },
          body: jsonEncode({}),
        ).timeout(const Duration(seconds: 15));
        if (response.statusCode >= 400) {
          String msg = 'Failed to accept order (${response.statusCode})';
          try {
            final parsed = jsonDecode(response.body);
            if (parsed is Map && parsed['message'] != null) msg = parsed['message'].toString();
          } catch (_) {}
          throw Exception(msg);
        }
      }
      OrderHistoryView.invalidateCache();
      await _fetchSellerOrders(forceRefresh: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Order accepted! The buyer has been notified.'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to accept: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _confirmAndDeclineOrder(String orderId, [String? itemName]) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red, size: 24),
            SizedBox(width: 8),
            Text(
              'Decline Order?',
              style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ],
        ),
        content: Text(
          itemName != null
              ? 'Are you sure you want to decline the order for "$itemName"? The buyer will be notified immediately.'
              : 'Are you sure you want to decline this order?',
          style: const TextStyle(fontFamily: 'Inter', fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(fontFamily: 'Outfit', color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Decline Order', style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      bool rpcSucceeded = false;
      try {
        final rpcRes = await SupabaseConfig.client.rpc(
          'cancel_order_as_seller',
          params: {'p_order_id': orderId, 'p_reason': 'Declined by seller'},
        ).timeout(const Duration(seconds: 15));
        if (rpcRes is Map && rpcRes['success'] == true) {
          rpcSucceeded = true;
        }
      } catch (rpcErr) {
        debugPrint('cancel_order_as_seller RPC attempt: $rpcErr');
      }

      if (!rpcSucceeded) {
        final token = await SecureTokenService.getBearerToken();
        final url = Uri.parse('${ApiConfig.ordersUrl}/$orderId/decline');
        final response = await http.post(
          url,
          headers: {
            'Content-Type': 'application/json',
            if (token != null) 'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'reason': 'Declined by seller'}),
        ).timeout(const Duration(seconds: 15));
        if (response.statusCode >= 400) {
          String msg = 'Failed to decline order';
          try {
            final parsed = jsonDecode(response.body);
            if (parsed is Map && parsed['message'] != null) msg = parsed['message'].toString();
          } catch (_) {}
          throw Exception(msg);
        }
      }
      OrderHistoryView.invalidateCache();
      await _fetchSellerOrders(forceRefresh: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Order declined.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to decline: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  bool _isItemOutOfStock(Map<String, dynamic> order) {
    if (order['is_out_of_stock'] == true) return true;
    final variantRaw = order['product_variants'];
    if (variantRaw is Map) {
      final inv = variantRaw['inventory'];
      if (inv != null) {
        int stock = 0;
        if (inv is List && inv.isNotEmpty && inv[0] is Map) {
          stock = (inv[0]['stock_qty'] as num?)?.toInt() ?? 0;
        } else if (inv is Map) {
          stock = (inv['stock_qty'] as num?)?.toInt() ?? 0;
        }
        if (stock <= 0) return true;
      }
    }
    return false;
  }

  String? _getImageUrl(Map<String, dynamic> order) {
    final variant = order['product_variants'] as Map<String, dynamic>?;
    final product = variant?['products'] as Map<String, dynamic>?;
    final images = product?['product_images'] as List<dynamic>? ?? [];
    if (images.isEmpty) return null;
    return (images.firstWhere((img) => img['is_primary'] == true, orElse: () => images[0])['image_url'] as String?);
  }

  String _getProductName(Map<String, dynamic> order) {
    final variant = order['product_variants'] as Map<String, dynamic>?;
    final product = variant?['products'] as Map<String, dynamic>?;
    return product?['name'] ?? 'Unknown Product';
  }

  List<Map<String, dynamic>> _filterOrders(List<Map<String, dynamic>> list, String filter) {
    if (filter == 'All') return list;
    return list.where((order) {
      final status = (order['status'] as String? ?? '').trim().toUpperCase();
      switch (filter) {
        case 'In Escrow':
          return status == 'ESCROWED' || status == 'PAYMENT_SUBMITTED';
        case 'Awaiting':
          return status == 'PENDING_SELLER_ACCEPT' || status == 'PLACED' || status == 'AWAITING_PAYMENT';
        case 'To Pickup':
          return status == 'MEETUP_SCHEDULED' ||
              status == 'HANDOFF_PENDING' ||
              status == 'SELLER_ACCEPTED' ||
              status == 'APPROVED' ||
              status == 'ACCEPTED';
        case 'Completed':
          return status == 'COMPLETED' ||
              status == 'PAYMENT_VERIFIED' ||
              status == 'RETURN_COMPLETED';
        case 'Cancelled':
          return status == 'CANCELLED' ||
              status == 'DECLINED' ||
              status == 'REJECTED' ||
              status == 'REFUNDED' ||
              status == 'REFUND_COMPLETED';
        default:
          return true;
      }
    }).toList();
  }

  Widget _buildFilterBar({required bool isDark, required bool isSeller}) {
    final filters = ['All', 'In Escrow', 'Awaiting', 'To Pickup', 'Completed', 'Cancelled'];
    final selectedFilter = isSeller ? _selectedSellerFilter : _selectedBuyerFilter;

    return Padding(
      padding: const EdgeInsets.only(top: 2.0, bottom: 6.0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: filters.map((filter) {
            final isSelected = selectedFilter == filter;
            return Padding(
              padding: const EdgeInsets.only(right: 8.0),
              child: InkWell(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    if (isSeller) {
                      _selectedSellerFilter = filter;
                    } else {
                      _selectedBuyerFilter = filter;
                    }
                  });
                },
                borderRadius: BorderRadius.circular(24),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? TeknoyTheme.citMaroon
                        : (isDark ? TeknoyTheme.darkSurfaceRaised : Colors.white),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: isSelected
                          ? TeknoyTheme.citMaroon
                          : (isDark ? const Color(0xFF2C2C3A) : const Color(0xFFE2E8F0)),
                      width: 1,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: TeknoyTheme.citMaroon.withValues(alpha: 0.28),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ],
                  ),
                  child: Text(
                    filter,
                    style: TextStyle(
                      fontFamily: 'Outfit',
                      fontSize: 13,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                      color: isSelected
                          ? Colors.white
                          : (isDark ? Colors.white70 : const Color(0xFF475569)),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildOrdersEmptyState({
    required bool isDark,
    required bool isSeller,
    required String filter,
  }) {
    return Center(
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Procedural 3D Campus Parcel Illustration
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    TeknoyTheme.citGold.withValues(alpha: isDark ? 0.2 : 0.15),
                    TeknoyTheme.citMaroon.withValues(alpha: isDark ? 0.05 : 0.04),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 52,
                    height: 48,
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF2D1B16) : const Color(0xFFE8D5C4),
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.1),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Stack(
                      children: [
                        Center(
                          child: Container(
                            width: 12,
                            height: 48,
                            color: TeknoyTheme.citMaroon,
                          ),
                        ),
                        Center(
                          child: Container(
                            width: 52,
                            height: 12,
                            color: TeknoyTheme.citMaroon,
                          ),
                        ),
                        Center(
                          child: Container(
                            width: 18,
                            height: 18,
                            decoration: const BoxDecoration(
                              color: TeknoyTheme.citGold,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.school_rounded,
                              size: 11,
                              color: Color(0xFF4A3800),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text(
              filter == 'All'
                  ? (isSeller ? 'No incoming orders' : 'No purchases yet')
                  : 'No orders under $filter',
              style: TextStyle(
                fontFamily: 'Outfit',
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : TeknoyTheme.lightTextPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              isSeller
                  ? 'Orders placed for your campus items will appear here for you to accept.'
                  : 'Pre-loved uniforms, textbooks, and campus supplies will show up here once ordered.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 13,
                color: isDark ? Colors.white54 : TeknoyTheme.lightTextSecondary,
                height: 1.4,
              ),
            ),
            if (!isSeller) ...[
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  if (widget.onNavigateTab != null) {
                    widget.onNavigateTab!(0);
                  } else if (Navigator.canPop(context)) {
                    Navigator.pop(context);
                  }
                },
                icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                label: const Text('Browse Campus Deals'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: TeknoyTheme.citMaroon,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _openChatForOrder(Map<String, dynamic> order) async {
    try {
      final buyerId = order['buyer_id'] as String?;
      final sellerId = order['seller_id'] as String?;
      if (buyerId == null || sellerId == null) return;

      final variant = order['product_variants'] as Map<String, dynamic>?;
      final prod = variant?['products'] as Map<String, dynamic>?;
      final productId = prod?['product_id'] as String? ?? 'prod-${order['order_id']}';
      final totalAmount = double.tryParse(order['total_amount']?.toString() ?? '0') ?? 0.0;
      final unitPrice = double.tryParse(prod?['base_price']?.toString() ?? '') ?? totalAmount;

      final product = Product(
        id: productId,
        title: _getProductName(order),
        description: '',
        price: unitPrice,
        category: 'Campus Gear',
        condition: 'Like New',
        sellerId: sellerId,
        imageUrl: _getImageUrl(order),
        isPreorderEnabled: order['is_preorder'] == true || prod?['is_preorder_enabled'] == true,
        createdAt: DateTime.tryParse(order['created_at']?.toString() ?? '') ?? DateTime.now(),
      );

      final chatService = ref.read(chatServiceProvider);
      final roomId = await chatService.getOrCreateChatRoom(
        buyerId: buyerId,
        sellerId: sellerId,
        productId: product.id,
      );

      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatView(product: product, roomId: roomId),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open chat: $e')),
        );
      }
    }
  }

  Future<void> _callSpringOrderAction(
    String orderId,
    String action,
    Map<String, dynamic> body,
    String successMsg,
  ) async {
    try {
      final token = await SecureTokenService.getBearerToken();
      final url = Uri.parse('${ApiConfig.ordersUrl}/$orderId/$action');
      final response = await http
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              if (token != null) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode >= 400) {
        String msg = 'Action failed (${response.statusCode})';
        try {
          final parsed = jsonDecode(response.body);
          if (parsed is Map && parsed['message'] != null) {
            msg = parsed['message'].toString();
          }
        } catch (_) {}
        throw Exception(msg);
      }

      OrderHistoryView.invalidateCache();
      await _fetchSellerOrders(forceRefresh: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMsg), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Action failed: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _showGcashProofModal(Map<String, dynamic> order) async {
    final orderId = order['order_id']?.toString() ?? '';
    final sessionId = order['paymongo_checkout_session_id']?.toString();
    final amount = order['total_amount']?.toString() ?? '0';
    final status = order['status']?.toString() ?? '';

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.account_balance_wallet_rounded, color: Colors.indigo, size: 22),
            SizedBox(width: 8),
            Text(
              'GCash Payment Status',
              style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold, fontSize: 17),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Amount: ₱ $amount', style: const TextStyle(fontFamily: 'Inter', fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('Current Status: $status', style: const TextStyle(fontFamily: 'Inter', fontSize: 13)),
            if (sessionId != null && sessionId.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'PayMongo Session: $sessionId',
                style: const TextStyle(fontFamily: 'Inter', fontSize: 12, color: Colors.grey),
              ),
            ],
            const SizedBox(height: 10),
            const Text(
              'Sync with PayMongo to check if the buyer\'s GCash payment has cleared into escrow.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 12.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _callSpringOrderAction(
                orderId,
                'sync-payment',
                {},
                'Payment status synced!',
              );
            },
            icon: const Icon(Icons.sync_rounded, size: 16),
            label: const Text('Sync Payment'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.indigo,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderCard({
    required Map<String, dynamic> order,
    required bool isDark,
    required bool isSeller,
  }) {
    final status = order['status'] as String? ?? '';
    final imageUrl = _getImageUrl(order);
    final productName = _getProductName(order);
    final isPending = status == 'PENDING_SELLER_ACCEPT' || status == 'PLACED';
    final isPreorder = order['is_preorder'] == true ||
        (order['pickup_location'] as String? ?? '').contains('[PRE-ORDER]');

    final otherPartyName = isSeller
        ? (order['buyer_name'] as String? ?? 'Buyer')
        : (order['seller_name'] as String? ?? 'Seller');
    final otherPartyLabel = isSeller ? 'Buyer' : 'Seller';
    final otherPartyContact = isSeller
        ? (order['buyer_contact'] as String?)
        : (order['seller_contact'] as String?);

    final pickupLocation = OrderUiHelper.cleanLocation(order['pickup_location'] as String?);
    final pickupDay = order['pickup_day'] as String? ?? '—';
    final pickupTime = order['pickup_time'] as String? ?? '—';
    final rawPayment = order['payment_method'] as String? ?? 'CASH_ON_PICKUP';
    final paymentMethod = (rawPayment == 'GCASH' || rawPayment == 'GCash') ? 'GCash' : 'Cash on Pickup';

    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      tween: Tween(begin: 0, end: 1),
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child),
      ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: isDark ? TeknoyTheme.darkSurface : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isPending
                ? Colors.orange.withValues(alpha: 0.35)
                : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
            width: isPending ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              HapticFeedback.lightImpact();
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => OrderDetailView(order: order, isSeller: isSeller),
                ),
              ).then((_) => isSeller ? _fetchSellerOrders(forceRefresh: true) : _fetchBuyerOrders(forceRefresh: true));
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top Row: Image + Product Name + Status Badge
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: imageUrl != null
                            ? Image.network(
                                imageUrl,
                                semanticLabel: 'Product photo',
                                width: 54,
                                height: 54,
                                fit: BoxFit.cover,
                                loadingBuilder: (_, child, progress) => progress == null
                                    ? child
                                    : const ImagePlaceholder(
                                        width: 54,
                                        height: 54,
                                        icon: Icons.image_outlined,
                                        iconSize: 16,
                                      ),
                                errorBuilder: (_, __, ___) => const ImagePlaceholder(
                                  width: 54,
                                  height: 54,
                                  iconSize: 16,
                                ),
                              )
                            : Container(
                                width: 54,
                                height: 54,
                                color: isDark ? TeknoyTheme.darkCardBorder : const Color(0xFFF1F5F9),
                                child: const Icon(Icons.receipt_long_rounded, color: Colors.grey),
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              productName,
                              style: TextStyle(
                                fontFamily: 'Outfit',
                                fontWeight: FontWeight.bold,
                                fontSize: 15.5,
                                color: isDark ? Colors.white : TeknoyTheme.lightTextPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '₱ ${order['total_amount']}',
                              style: const TextStyle(
                                fontFamily: 'Outfit',
                                fontWeight: FontWeight.bold,
                                color: TeknoyTheme.citMaroon,
                                fontSize: 14.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OrderUiHelper.buildStatusBadge(
                        status: status,
                        isOutOfStock: _isItemOutOfStock(order),
                        fontSize: 10,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Chat',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: () => _openChatForOrder(order),
                        icon: Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 18,
                          color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                        ),
                      ),
                    ],
                  ),

                  // Fluid Info Rows (No nested box-within-a-box container!)
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        size: 14,
                        color: isDark ? const Color(0xFFFF8585) : TeknoyTheme.citMaroon,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '$pickupLocation • $pickupDay · $pickupTime',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark ? Colors.white70 : const Color(0xFF334155),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Icon(
                        Icons.person_outline_rounded,
                        size: 14,
                        color: isDark ? Colors.white38 : TeknoyTheme.lightTextMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '$otherPartyLabel: $otherPartyName • $paymentMethod',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12,
                            color: isDark ? Colors.white54 : TeknoyTheme.lightTextSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (otherPartyContact != null && otherPartyContact.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.phone_outlined, size: 12, color: isDark ? Colors.white38 : TeknoyTheme.lightTextMuted),
                        const SizedBox(width: 3),
                        Text(
                          otherPartyContact,
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 11.5,
                            color: isDark ? Colors.white54 : TeknoyTheme.lightTextSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),

                  // Compact 4-stage stepper on My Purchases cards
                  if (!isSeller)
                    OrderStatusStepper(
                      isPreorder: isPreorder,
                      status: status,
                      isSeller: false,
                      isDark: isDark,
                      compact: true,
                    ),

                  // Seller-only: Inline queue action buttons
                  if (isSeller && isPending) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _confirmAndDeclineOrder(order['order_id'], productName),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: const Text('Decline', style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold)),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red,
                              side: const BorderSide(color: Colors.red),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () => _acceptOrder(order['order_id']),
                            icon: const Icon(Icons.check_rounded, size: 16, color: Colors.white),
                            label: const Text('Accept', style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold, color: Colors.white)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green,
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (isSeller &&
                      paymentMethod == 'GCash' &&
                      (status == 'AWAITING_PAYMENT' || status == 'PAYMENT_SUBMITTED')) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => _showGcashProofModal(order),
                        icon: const Icon(Icons.account_balance_wallet_rounded, size: 16),
                        label: const Text('Inspect GCash Proof', style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.indigo,
                          side: const BorderSide(color: Colors.indigo),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(vertical: 9),
                        ),
                      ),
                    ),
                  ] else if (isSeller &&
                      ((status == 'ACCEPTED' && paymentMethod != 'GCash') ||
                          status == 'ESCROWED' ||
                          status == 'PAYMENT_VERIFIED')) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () => _callSpringOrderAction(
                          order['order_id'].toString(),
                          'schedule',
                          {},
                          'Meetup confirmed & handoff code generated!',
                        ),
                        icon: const Icon(Icons.calendar_month_rounded, size: 16, color: Colors.white),
                        label: Text(
                          paymentMethod != 'GCash' ? 'Confirm Cash-on-Meetup' : 'Confirm Meetup',
                          style: const TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: TeknoyTheme.citMaroon,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(vertical: 9),
                        ),
                      ),
                    ),
                  ] else if (isSeller &&
                      (status == 'MEETUP_SCHEDULED' || status == 'HANDOFF_PENDING')) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => OrderDetailView(order: order, isSeller: true),
                            ),
                          ).then((_) => _fetchSellerOrders(forceRefresh: true));
                        },
                        icon: const Icon(Icons.qr_code_scanner_rounded, size: 16, color: Colors.white),
                        label: const Text(
                          'Advance Handover',
                          style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal.shade700,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(vertical: 9),
                        ),
                      ),
                    ),
                  ],

                  // Subtle Footer Link
                  if (!isPending || !isSeller) ...[
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                          'Tap for details',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 11.5,
                            color: isDark ? Colors.white30 : TeknoyTheme.lightTextMuted,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.arrow_forward_ios_rounded,
                          size: 10,
                          color: isDark ? Colors.white30 : TeknoyTheme.lightTextMuted,
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Switching to the Orders tab counts as seeing the list shown there.
    ref.listen<bool>(ordersTabVisibleProvider, (prev, visible) {
      if (visible && prev != true) _markVisibleListSeen();
    });
    // News for the list already on screen is seen immediately.
    ref.listen<OrderBadgeCounts>(orderBadgeProvider, (_, next) {
      final shown = _visibleList == OrderList.incoming ? next.incoming : next.purchases;
      if (shown > 0) _markVisibleListSeen();
    });
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final user = ref.watch(authStateProvider).valueOrNull;
    final isSellerUser = _isSeller || (user?.isSeller ?? false);

    // Pure Student Buyer or Unverified/Pending Seller: Focused entirely on purchases without confusing incoming seller tabs
    if (!isSellerUser) {
      final buyerList = _buildBuyerPurchasesList(isDark);
      if (widget.embedded) {
        return buyerList;
      }
      return Scaffold(
        extendBodyBehindAppBar: true,
        backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBgAlt,
        appBar: AppBar(
          toolbarHeight: 46.0,
          title: const Text(
            'My Purchases',
            style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold),
          ),
          centerTitle: true,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          systemOverlayStyle: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        ),
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.22, 1.0],
              colors: isDark
                  ? [
                      const Color(0xFF221115),
                      const Color(0xFF140D10),
                      TeknoyTheme.darkBg,
                    ]
                  : [
                      const Color(0xFFFFEDE1),
                      const Color(0xFFFFF7F2),
                      TeknoyTheme.lightBgAlt,
                    ],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 46.0),
              child: buyerList,
            ),
          ),
        ),
      );
    }

    // Verified Campus Seller: Unified Orders Hub with both purchases and incoming customer orders
    final badges = ref.watch(orderBadgeProvider);
    final pendingCount = badges.incoming;
    final purchasesCount = badges.purchases;
    final controller = _tabController ?? TabController(length: 2, vsync: this);

    final segmentedTabBar = Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF221619) : const Color(0xFFF0EAE4),
        borderRadius: BorderRadius.circular(24),
      ),
      child: TabBar(
        controller: controller,
        dividerColor: Colors.transparent,
        indicatorSize: TabBarIndicatorSize.tab,
        indicator: BoxDecoration(
          color: isDark ? TeknoyTheme.darkSurfaceRaised : Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        labelStyle: const TextStyle(
          fontFamily: 'Outfit',
          fontWeight: FontWeight.bold,
          fontSize: 13.5,
        ),
        unselectedLabelStyle: const TextStyle(
          fontFamily: 'Outfit',
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
        ),
        labelColor: TeknoyTheme.citMaroon,
        unselectedLabelColor: isDark ? Colors.white60 : const Color(0xFF64748B),
        tabs: [
          Tab(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('My Purchases'),
                if (purchasesCount > 0) ...[
                  const SizedBox(width: 6),
                  _OrderTabBadge(count: purchasesCount),
                ],
              ],
            ),
          ),
          Tab(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Incoming Orders'),
                if (pendingCount > 0) ...[
                  const SizedBox(width: 6),
                  _OrderTabBadge(count: pendingCount),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    final tabViews = TabBarView(
      controller: controller,
      children: [
        _buildBuyerPurchasesList(isDark),
        _buildSellerOrdersList(isDark),
      ],
    );

    if (widget.embedded) {
      return Column(
        children: [
          segmentedTabBar,
          Expanded(child: tabViews),
        ],
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBgAlt,
      appBar: AppBar(
        toolbarHeight: 46.0,
        title: const Text(
          'Orders Hub',
          style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56.0),
          child: segmentedTabBar,
        ),
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.22, 1.0],
            colors: isDark
                ? [
                    const Color(0xFF221115),
                    const Color(0xFF140D10),
                    TeknoyTheme.darkBg,
                  ]
                : [
                    const Color(0xFFFFEDE1),
                    const Color(0xFFFFF7F2),
                    TeknoyTheme.lightBgAlt,
                  ],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.only(top: 46.0 + 56.0),
            child: tabViews,
          ),
        ),
      ),
    );
  }

  Widget _buildBuyerPurchasesList(bool isDark) {
    final filtered = _filterOrders(_buyerOrders, _selectedBuyerFilter);
    return Container(
      color: Colors.transparent,
      child: Column(
        children: [
          _buildFilterBar(isDark: isDark, isSeller: false),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _fetchBuyerOrders(forceRefresh: true),
              color: TeknoyTheme.citMaroon,
              child: _isLoadingBuyer
                  ? const Center(child: CircularProgressIndicator(color: TeknoyTheme.citMaroon))
                  : filtered.isEmpty
                      ? _buildOrdersEmptyState(isDark: isDark, isSeller: false, filter: _selectedBuyerFilter)
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics(),
                          ),
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          itemCount: filtered.length,
                          itemBuilder: (context, i) => _buildOrderCard(order: filtered[i], isDark: isDark, isSeller: false),
                        ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSellerOrdersList(bool isDark) {
    final filtered = _filterOrders(_sellerOrders, _selectedSellerFilter);
    return Container(
      color: Colors.transparent,
      child: Column(
        children: [
          _buildFilterBar(isDark: isDark, isSeller: true),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _fetchSellerOrders(forceRefresh: true),
              color: TeknoyTheme.citMaroon,
              child: _isLoadingSeller
                  ? const Center(child: CircularProgressIndicator(color: TeknoyTheme.citMaroon))
                  : filtered.isEmpty
                      ? _buildOrdersEmptyState(isDark: isDark, isSeller: true, filter: _selectedSellerFilter)
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics(),
                          ),
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          itemCount: filtered.length,
                          itemBuilder: (context, i) => _buildOrderCard(order: filtered[i], isDark: isDark, isSeller: true),
                        ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "+N" pill on the My Purchases / Incoming Orders tabs.
class _OrderTabBadge extends StatelessWidget {
  final int count;
  const _OrderTabBadge({required this.count});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('order-tab-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: TeknoyTheme.citMaroon,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(
          fontFamily: 'Outfit',
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }
}
