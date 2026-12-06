import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:teknoycart/core/models/product.dart';
import 'package:teknoycart/core/theme.dart';
import 'package:teknoycart/core/utils/motion.dart';
import 'package:teknoycart/core/utils/order_ui_helper.dart';
import 'package:teknoycart/core/supabase_client.dart';
import 'package:teknoycart/core/providers/seller_gcash_provider.dart';
import 'package:teknoycart/features/auth/providers/auth_provider.dart';
import 'package:teknoycart/features/chat/providers/chat_provider.dart';
import 'package:teknoycart/features/checkout/providers/cart_provider.dart';
import 'package:teknoycart/features/checkout/models/checkout_item.dart';
import 'package:teknoycart/features/checkout/models/cart_summary.dart';
import 'package:teknoycart/features/checkout/services/checkout_submitter.dart';
import 'package:teknoycart/features/checkout/services/checkout_error_mapper.dart';
import 'package:teknoycart/core/utils/request_id.dart';
import 'package:teknoycart/features/checkout/models/campus_landmark.dart';
import 'package:teknoycart/features/checkout/models/variant_resolution.dart';
import 'package:teknoycart/features/checkout/views/widgets/checkout_section_header.dart';
import 'package:teknoycart/features/checkout/views/widgets/checkout_success_dialog.dart';
import 'package:teknoycart/features/checkout/views/order_history_view.dart';
import 'package:teknoycart/features/chat/views/inbox_view.dart';

/// Transactional Checkout and Verification page representing Phase 4.
/// Confirms the agreed price and coordinates campus pickup locations.
class CheckoutView extends ConsumerStatefulWidget {
  final Product? product;
  final bool isDirectBuy;
  final double? agreedPrice;
  final String? roomId;
  final int quantity;
  final List<CheckoutItem>? items;
  final bool isReservation;
  final bool isPreorder;
  final String? variantName;

  const CheckoutView({
    super.key,
    this.product,
    this.isDirectBuy = false,
    this.agreedPrice,
    this.roomId,
    this.quantity = 1,
    this.items,
    this.isReservation = false,
    this.isPreorder = false,
    this.variantName,
  });

  @override
  ConsumerState<CheckoutView> createState() => _CheckoutViewState();
}

class _CheckoutViewState extends ConsumerState<CheckoutView> {
  final _formKey = GlobalKey<FormState>();

  String _selectedLocation = 'Library Lobby';
  String _selectedDay = 'Today';
  String _selectedTimeSlot = '12:00 PM - 01:30 PM';

  // FIX #3: Renamed from 'Cash on Delivery' to 'Cash on Pickup' to match campus meetup model.
  String _selectedPaymentMethod = 'Cash on Pickup';

  // FIX #1: Per-item reservation map. Key = product.id, Value = isReservation.
  final Map<String, bool> _itemReservationMap = {};
  // FIX #1: Track resolved variant IDs per product to avoid re-querying on submit.
  final Map<String, String> _resolvedVariantIds = {};
  final Map<String, double> _variantAdditionalPrices = {};
  /// Why a line's variant could not be resolved (see resolveCheckoutVariant).
  final Map<String, VariantResolutionFailure> _variantFailures = {};

  Future<List<String>> _lookupVariantIds(
    String productId, {
    String? variantValue,
    required int limit,
  }) async {
    var query = SupabaseConfig.client
        .from('product_variants')
        .select('variant_id')
        .eq('product_id', productId);
    if (variantValue != null) query = query.eq('variant_value', variantValue);
    final rows = await query.limit(limit);
    return (rows as List)
        .map((r) => r['variant_id'] as String?)
        .whereType<String>()
        .toList();
  }
  bool _isLoadingInventory = true;

  /// Idempotency key for this checkout screen (see CheckoutSubmitter).
  late final String _clientRequestId = generateRequestId();

  bool get _isSingleProductCheckout => widget.isDirectBuy || widget.product != null;

  /// A buyer arriving from chat carries the price the seller accepted there.
  /// `place_orders_atomic(p_lines, p_payment_method, p_client_request_id,
  /// p_chat_id)` (migration V20) verifies that acceptance against the
  /// server-side `negotiated_deals` record before applying the price.
  ///
  /// Only a real chat room can prove the acceptance. Demo/offline rooms have
  /// no server-side deal, so checkout must show and charge the catalog price
  /// instead of advertising a price the server will reject.
  double? get _agreedPrice => _checkoutChatId == null ? null : widget.agreedPrice;

  /// The real chat room whose accepted offer authorizes the negotiated price.
  /// Demo rooms have no server-side deal, so they must not be sent as a UUID.
  String? get _checkoutChatId {
    final roomId = widget.roomId;
    if (widget.agreedPrice == null || roomId == null || roomId.isEmpty) {
      return null;
    }
    if (roomId == 'room-demo' || roomId.startsWith('demo-')) return null;
    return roomId;
  }

  /// True when the buyer arrived from a chat deal the server cannot verify.
  bool get _hasUnhonouredNegotiatedPrice =>
      widget.agreedPrice != null &&
      _checkoutChatId == null &&
      widget.product != null &&
      (widget.agreedPrice! - widget.product!.price).abs() >= 0.01;

  List<CheckoutItem> get _checkoutItems {
    if (_isSingleProductCheckout && widget.product != null) {
      return [
        CheckoutItem(
          product: widget.product!,
          price: _agreedPrice ?? widget.product!.price,
          quantity: widget.quantity,
          variantId: _resolvedVariantIds[widget.product!.id],
          variantName: widget.variantName,
        )
      ];
    }
    return widget.items ?? [];
  }

  // FIX #1: Reservation is true only if ANY item in the checkout is out of stock.
  bool get _isAnyItemReservation =>
      _itemReservationMap.values.any((isReserved) => isReserved);

  late final CheckoutPricing _pricing = CheckoutPricing(
    agreedPrice: _agreedPrice,
    variantAdditionalPrices: _variantAdditionalPrices,
  );

  double get _totalPrice => _pricing.totalPrice(_checkoutItems);


  final List<CampusLandmark> _landmarks = const [
    CampusLandmark(
      name: 'Library Lobby',
      description: 'CIT-U Main Library first floor entrance',
      icon: Icons.local_library_rounded,
    ),
    CampusLandmark(
      name: 'Canteen Area',
      description: 'Student center food court dining tables',
      icon: Icons.fastfood_rounded,
    ),
    CampusLandmark(
      name: 'Science Building Lobby',
      description: 'Science building ground floor lobby',
      icon: Icons.science_rounded,
    ),
    CampusLandmark(
      name: 'Admin Building Vestibule',
      description: 'Main administration building entrance',
      icon: Icons.business_rounded,
    ),
    CampusLandmark(
      name: 'Wildcat Circle',
      description: 'Main campus entrance rotary & fountain',
      icon: Icons.star_rounded,
    ),
    CampusLandmark(
      name: 'Main Gate',
      description: 'CIT-U main entrance security gate',
      icon: Icons.door_front_door_rounded,
    ),
    CampusLandmark(
      name: 'Espacio',
      description: 'Espacio',
      icon: Icons.park_rounded,
    ),
    CampusLandmark(
      name: 'GLE',
      description: 'Gregorio L. Escario Building',
      icon: Icons.apartment_rounded,
    ),
  ];

  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    if (widget.isPreorder) {
      _selectedDay = 'When Batch Ready (Est. 3-7 Days)';
    }
    _fetchAllInventoryStatuses();
  }

  // FIX #1 & #7: Fetches inventory for ALL items concurrently using Future.wait()
  // instead of checking only the first item sequentially.
  Future<void> _fetchAllInventoryStatuses() async {
    if (_checkoutItems.isEmpty) {
      if (mounted) setState(() => _isLoadingInventory = false);
      return;
    }

    try {
      final client = SupabaseConfig.client;

      // FIX #7: Run all inventory checks in parallel with multi-stage auto-heal.
      final futures = _checkoutItems.map((item) async {
        try {
          final resolution = await resolveCheckoutVariant(
            productId: item.product.id,
            variantId: item.variantId,
            variantName: item.variantName,
            lookup: _lookupVariantIds,
          );
          final String? variantId = resolution.variantId;
          if (!resolution.isResolved) {
            _variantFailures[item.product.id] = resolution.failure!;
            debugPrint('CHECKOUT: variant unresolved for ${item.product.id}: ${resolution.failure}');
          }

          if (variantId != null) {
            _resolvedVariantIds[item.product.id] = variantId;
            final variant = await client
                .from('product_variants')
                .select('additional_price')
                .eq('variant_id', variantId)
                .maybeSingle();
            _variantAdditionalPrices[item.product.id] =
                (variant?['additional_price'] as num?)?.toDouble() ?? 0;
          }

          Map<String, dynamic>? inventoryRecord;
          if (variantId != null && variantId.isNotEmpty) {
            inventoryRecord = await client
                .from('inventory')
                .select('stock_qty, reserved_qty')
                .eq('variant_id', variantId)
                .maybeSingle();
          }

          bool isReservation = false;
          if (inventoryRecord != null) {
            final int stockQty = inventoryRecord['stock_qty'] as int? ?? 0;
            final int reservedQty = inventoryRecord['reserved_qty'] as int? ?? 0;
            isReservation = (stockQty - reservedQty) <= 0;
          }
          return MapEntry(item.product.id, isReservation);
        } catch (_) {
          return MapEntry(item.product.id, false);
        }
      }).toList();

      final results = await Future.wait(futures);

      if (mounted) {
        setState(() {
          for (final entry in results) {
            _itemReservationMap[entry.key] = entry.value;
          }
          _isLoadingInventory = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingInventory = false);
    }
  }


  Future<void> _submitCheckout() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSubmitting = true);

    final authState = ref.read(authStateProvider).valueOrNull;
    final buyerId = authState?.id;

    if (buyerId == null) {
      setState(() => _isSubmitting = false);
      return;
    }

    try {
      final client = SupabaseConfig.client;
      final String dbPaymentMethod =
          _selectedPaymentMethod == 'GCash' ? 'GCASH' : 'CASH_ON_PICKUP';

      final orderLines = <Map<String, dynamic>>[];
      final resolvedVariantIds = <String>[];
      for (final item in _checkoutItems) {
        // ----------------------------------------------------------------
        // Stage 1: Resolve variant ID (multi-stage auto-heal, Ponytail C-4)
        // ----------------------------------------------------------------
        String? itemVariantId = _resolvedVariantIds[item.product.id];
        VariantResolutionFailure? failure = _variantFailures[item.product.id];
        if (itemVariantId == null) {
          try {
            final resolution = await resolveCheckoutVariant(
              productId: item.product.id,
              variantId: item.variantId,
              variantName: item.variantName,
              lookup: _lookupVariantIds,
            );
            itemVariantId = resolution.variantId;
            failure = resolution.failure;
          } catch (vErr) {
            debugPrint('CHECKOUT_VARIANT_RESOLVE_ERROR: $vErr');
          }
        }

        if (itemVariantId == null) {
          if (mounted) {
            setState(() => _isSubmitting = false);
            final message = failure == VariantResolutionFailure.ambiguous
                ? 'Choose a size or option for "${item.product.title}" on its product page before checking out.'
                : '"${item.product.title}" is not yet set up for purchase — '
                    'the seller has not configured its inventory. '
                    'Try messaging the seller via chat.';
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(message),
                backgroundColor: TeknoyTheme.error,
                duration: const Duration(seconds: 5),
              ),
            );
          }
          return; // Hard abort before any order is placed
        }

        // Submit exactly the unit price shown in the UI. For a Tawad deal this
        // is the seller-accepted price; the 4-argument RPC verifies it against
        // the server-side deal before the order is priced.
        final effectiveUnitPrice = _pricing.unitPrice(item);
        orderLines.add({
          'product_id': item.product.id,
          'variant_id': itemVariantId,
          'quantity': item.quantity,
          'unit_price': effectiveUnitPrice,
          'pickup_location': widget.isPreorder ? '[PRE-ORDER] $_selectedLocation' : _selectedLocation,
          'pickup_day': widget.isPreorder ? 'When Batch Ready (Est. 3-7 Days)' : _selectedDay,
          'pickup_time': _selectedTimeSlot,
          'is_preorder': widget.isPreorder,
        });
        resolvedVariantIds.add(itemVariantId);
      }

      // One RPC makes every line and inventory hold in the cart one transaction.
      // Same request id on every attempt: retries after a timeout return the
      // orders from the first attempt instead of duplicating them.
      final rpcResult = await CheckoutSubmitter(
        (fn, params) => client.rpc(fn, params: params),
      ).submit(
        lines: orderLines,
        paymentMethod: dbPaymentMethod,
        clientRequestId: _clientRequestId,
        chatId: _checkoutChatId,
      );
      if (!rpcResult.success) {
        throw CheckoutRejected(rpcResult.error);
      }

      final createdOrders = rpcResult.orders;
      for (var i = 0; i < _checkoutItems.length; i++) {
        final item = _checkoutItems[i];
        final itemVariantId = resolvedVariantIds[i];
        final order = createdOrders.firstWhere((row) => row['line_index'] == i);
        final orderId = order['order_id']?.toString();
        if (orderId == null) continue;
        try {
          final chatService = ref.read(chatServiceProvider);
          final activeRoomId = widget.roomId ?? await chatService.getOrCreateChatRoom(
            buyerId: buyerId,
            sellerId: item.product.sellerId,
            productId: item.product.id,
          );

          final handshakeMessage = widget.isPreorder
              ? '📦 [PRE-ORDER PLACED]\nHello! I placed a pre-order for ${item.product.title} (Qty: ${item.quantity}).\nEstimated lead time: 3-7 business days.\nPreferred campus availability: $_selectedTimeSlot at $_selectedLocation.\nPlease message me here once the batch arrives on campus!'
              : (_agreedPrice != null
                  ? '🤝 Handshake Deal Confirmed! Agreed Tawad Price: ₱${item.price.toStringAsFixed(2)}. Meetup requested for $_selectedDay ($_selectedTimeSlot) at $_selectedLocation.'
                  : '🤝 Handshake Deal Confirmed! Meetup requested for $_selectedDay ($_selectedTimeSlot) at $_selectedLocation.');

          await ref.read(chatControllerProvider.notifier).postMessage(
            senderId: buyerId,
            receiverId: item.product.sellerId,
            content: handshakeMessage,
            roomId: activeRoomId,
            product: item.product,
          );
        } catch (chatErr) {
          // Chat message failure is non-fatal: the order already exists in the DB.
          debugPrint('CHAT_CHECKOUT_MESSAGE_POST_ERROR: $chatErr');
        }
        if (!_isSingleProductCheckout) {
          ref.read(cartProvider.notifier).removeFromCart(item.product.id, itemVariantId);
          if (item.variantId != null && item.variantId != itemVariantId) {
            ref.read(cartProvider.notifier).removeFromCart(item.product.id, item.variantId);
          }
        }
      }

      OrderHistoryView.invalidateCache();
      InboxView.invalidateCache();
      ref.read(unreadChatCountNotifierProvider.notifier).fetchExactCount();
      if (mounted) {
        setState(() => _isSubmitting = false);
        _showSuccessDialog();
      }
    } catch (e) {
      // Catches RPC network errors, Postgres exceptions, and unexpected throws.
      // Because place_orders_atomic is a single DB transaction, any error here
      // means the inventory was NOT permanently altered for the failing item.
      debugPrint('CHECKOUT_SUBMIT_ERROR: $e');
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(checkoutErrorMessage(e)),
            backgroundColor: TeknoyTheme.error,
          ),
        );
      }
    }
  }

  void _showSuccessDialog() {
    CheckoutSuccessDialog.show(
      context,
      isPreorder: widget.isPreorder,
      totalPrice: _totalPrice,
    );
  }


  Widget _buildPreorderHeroBanner(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF1E0A0E), TeknoyTheme.darkSurface]
              : [const Color(0xFFFFFBF5), const Color(0xFFFFF5F5)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.35 : 0.45),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: TeknoyTheme.citMaroon.withValues(alpha: isDark ? 0.2 : 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: TeknoyTheme.citMaroon.withValues(alpha: 0.3),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: const Icon(Icons.hourglass_top_rounded, color: TeknoyTheme.citGold, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.2 : 0.15),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: TeknoyTheme.citGold.withValues(alpha: 0.5), width: 0.8),
                  ),
                  child: const Text(
                    'EST. 3–7 BUSINESS DAYS',
                    style: TextStyle(
                      fontFamily: 'Outfit',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: TeknoyTheme.citGold,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Made-to-Order / Batch Production',
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: isDark ? Colors.white : TeknoyTheme.citMaroonDark,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'This item is prepared on demand. Campus pickup will not take place today or tomorrow. Please specify your availability hours below so the seller can coordinate with your schedule when the batch arrives.',
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 12,
                    height: 1.4,
                    color: isDark ? Colors.white70 : TeknoyTheme.citMaroonDark.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNegotiatedPriceNotice(bool isDark) {
    final listPrice = widget.product!.price;
    return Container(
      key: const Key('negotiated_price_notice'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2A1C0A) : const Color(0xFFFFF8E7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: TeknoyTheme.citGold.withValues(alpha: 0.6)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, size: 20, color: TeknoyTheme.citGold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'This order uses the listed price of ₱${listPrice.toStringAsFixed(2)}. '
              'The chat-agreed price cannot be verified for this chat, so it is not applied.',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 12.5,
                height: 1.4,
                color: isDark ? Colors.white70 : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTawadDealHeroBanner(bool isDark) {
    final double asking = _pricing.askingPrice(_checkoutItems, productPrice: widget.product?.price);
    final double agreed = _agreedPrice ?? 0.0;
    final double discount = _pricing.discount(_checkoutItems, productPrice: widget.product?.price);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF2A1C0A), TeknoyTheme.darkSurface]
              : [const Color(0xFFFFFDF5), const Color(0xFFFFF8E7)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.45 : 0.6),
          width: 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.15 : 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [TeknoyTheme.citGold, Color(0xFFFFA000)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: TeknoyTheme.citGold.withValues(alpha: 0.35),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: const Icon(Icons.handshake_rounded, color: Colors.black87, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.25 : 0.2),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: TeknoyTheme.citGold.withValues(alpha: 0.6), width: 0.8),
                  ),
                  child: Text(
                    discount > 0
                        ? 'AGREED PRICE • SAVE ₱${discount.toStringAsFixed(2)}'
                        : 'AGREED TAWAD PRICE LOCK',
                    style: TextStyle(
                      fontFamily: 'Outfit',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroonDark,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Campus Meetup Handshake Deal',
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: isDark ? Colors.white : TeknoyTheme.citMaroonDark,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Seller agreed to your offer of ₱${agreed.toStringAsFixed(2)}${discount > 0 ? ' (original: ₱${asking.toStringAsFixed(2)})' : ''}. Confirm your meetup landmark and schedule below to finalize the handshake reservation.',
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 12,
                    height: 1.4,
                    color: isDark ? Colors.white70 : TeknoyTheme.citMaroonDark.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProductSpotlightCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? TeknoyTheme.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder,
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.15 : 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: _checkoutItems.length == 1
          ? Row(
              children: [
                Container(
                  width: 85,
                  height: 85,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: TeknoyTheme.citGold.withValues(alpha: 0.3),
                      width: 1.5,
                    ),
                    image: DecorationImage(
                      image: NetworkImage(_checkoutItems.first.product.imageUrl ?? ''),
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _checkoutItems.first.product.title,
                        style: TextStyle(
                          fontFamily: 'Outfit',
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Quantity: ${_checkoutItems.first.quantity} | Category: ${_checkoutItems.first.product.category}',
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 12,
                          color: isDark ? Colors.white60 : Colors.black54,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF251C12)
                                  : TeknoyTheme.citGold.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: TeknoyTheme.citGold.withValues(alpha: 0.4),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              OrderUiHelper.formatCondition(_checkoutItems.first.product.condition),
                              style: TextStyle(
                                fontFamily: 'Outfit',
                                fontSize: 11,
                                color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroonDark,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          if (_agreedPrice != null) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: TeknoyTheme.citGold.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: TeknoyTheme.citGold,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.handshake_rounded, size: 11, color: TeknoyTheme.citGold),
                                  const SizedBox(width: 4),
                                  Text(
                                    'TAWAD DEAL',
                                    style: TextStyle(
                                      fontFamily: 'Outfit',
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroonDark,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const Spacer(),
                          // High-contrast WCAG AAA price display:
                          // citGold in dark mode (9.77:1), citMaroon in light mode (10.95:1)
                          if (_agreedPrice != null && _agreedPrice! < _checkoutItems.first.product.price) ...[
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '₱${_checkoutItems.first.product.price.toStringAsFixed(2)}',
                                  style: TextStyle(
                                    fontFamily: 'Inter',
                                    fontSize: 11,
                                    decoration: TextDecoration.lineThrough,
                                    color: isDark ? Colors.white38 : Colors.black38,
                                  ),
                                ),
                                Text(
                                  '₱${_checkoutItems.first.price.toStringAsFixed(2)}',
                                  style: TextStyle(
                                    fontFamily: 'Outfit',
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                                  ),
                                ),
                              ],
                            ),
                          ] else ...[
                            Text(
                              '₱${_checkoutItems.first.price.toStringAsFixed(2)}',
                              style: TextStyle(
                                fontFamily: 'Outfit',
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Cart Items (${_checkoutItems.length})',
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : TeknoyTheme.citMaroonDark,
                  ),
                ),
                const SizedBox(height: 10),
                Divider(color: isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
                const SizedBox(height: 8),
                ..._checkoutItems.map((item) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12.0),
                    child: Row(
                      children: [
                        Container(
                          width: 55,
                          height: 55,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: TeknoyTheme.citGold.withValues(alpha: 0.25),
                              width: 1,
                            ),
                            image: DecorationImage(
                              image: NetworkImage(item.product.imageUrl ?? ''),
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.product.title,
                                style: TextStyle(
                                  fontFamily: 'Outfit',
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: isDark ? Colors.white : Colors.black87,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Text(
                                    'Qty: ${item.quantity} | ₱${item.price.toStringAsFixed(2)} each',
                                    style: TextStyle(
                                      fontFamily: 'Inter',
                                      fontSize: 11.5,
                                      color: isDark ? Colors.white60 : Colors.black54,
                                    ),
                                  ),
                                  if (item.variantName != null && item.variantName!.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: TeknoyTheme.citMaroon.withValues(alpha: 0.08),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        'Size: ${item.variantName}',
                                        style: const TextStyle(
                                          fontFamily: 'Outfit',
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: TeknoyTheme.citMaroon,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        Text(
                          '₱${(item.price * item.quantity).toStringAsFixed(2)}',
                          style: TextStyle(
                            fontFamily: 'Outfit',
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
    );
  }

  Widget _buildLandmarkCard(CampusLandmark landmark, bool isSelected, bool isDark) {
    return AnimatedContainer(
      duration: Motion.duration(context, const Duration(milliseconds: 220)),
      width: 175,
      margin: const EdgeInsets.only(right: 12),
      decoration: BoxDecoration(
        gradient: isSelected
            ? const LinearGradient(
                colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        color: isSelected
            ? null
            : (isDark ? TeknoyTheme.darkSurface : Colors.white),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isSelected
              ? TeknoyTheme.citGold
              : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
          width: isSelected ? 2.0 : 1.2,
        ),
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: TeknoyTheme.citMaroon.withValues(alpha: 0.35),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.1 : 0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _selectedLocation = landmark.name);
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Icon(
                      landmark.icon,
                      color: isSelected
                          ? TeknoyTheme.citGold
                          : (isDark ? Colors.white70 : TeknoyTheme.citMaroon),
                      size: 26,
                    ),
                    if (isSelected)
                      const Icon(
                        Icons.check_circle_rounded,
                        color: TeknoyTheme.citGold,
                        size: 20,
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      landmark.name,
                      style: TextStyle(
                        fontFamily: 'Outfit',
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: isSelected
                            ? Colors.white
                            : (isDark ? Colors.white : Colors.black87),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      landmark.description,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 10.5,
                        color: isSelected
                            ? Colors.white.withValues(alpha: 0.8)
                            : (isDark ? Colors.white54 : Colors.black54),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreorderScheduleClarification(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? TeknoyTheme.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: TeknoyTheme.citGold.withValues(alpha: 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.1 : 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, color: TeknoyTheme.citGold, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Select your preferred weekly campus time window below. The seller will use this to schedule your pickup once the batch arrives on campus.',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 12,
                height: 1.4,
                color: isDark ? Colors.white70 : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCustomDateTime() async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 30)),
    );
    if (pickedDate == null || !mounted) return;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (pickedTime == null || !mounted) return;

    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final formattedDate = '${months[pickedDate.month - 1]} ${pickedDate.day}';
    final formattedTime = pickedTime.format(context);
    setState(() {
      _selectedDay = formattedDate;
      _selectedTimeSlot = formattedTime;
    });
  }

  Widget _buildDayChips(bool isDark) {
    final presetDays = ['Today', 'Tomorrow', 'Next Day'];
    final isCustomSelected = !presetDays.contains(_selectedDay);
    final options = [...presetDays, isCustomSelected ? _selectedDay : 'Custom...'];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.asMap().entries.map((entry) {
        final idx = entry.key;
        final label = entry.value;
        final isCustomChip = idx == options.length - 1;
        final isSelected = isCustomChip ? isCustomSelected : _selectedDay == label;

        return AnimatedContainer(
          duration: Motion.duration(context, const Duration(milliseconds: 200)),
          decoration: BoxDecoration(
            gradient: isSelected
                ? const LinearGradient(
                    colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  )
                : null,
            color: isSelected
                ? null
                : (isDark ? TeknoyTheme.darkSurface : Colors.white),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? TeknoyTheme.citGold
                  : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
              width: isSelected ? 1.8 : 1.2,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: TeknoyTheme.citMaroon.withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                HapticFeedback.selectionClick();
                if (isCustomChip) {
                  _pickCustomDateTime();
                } else {
                  setState(() => _selectedDay = label);
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isCustomChip) ...[
                      Icon(
                        Icons.calendar_today_rounded,
                        size: 13,
                        color: isSelected
                            ? TeknoyTheme.citGold
                            : (isDark ? Colors.white70 : Colors.black54),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Text(
                      label,
                      style: TextStyle(
                        fontFamily: 'Outfit',
                        fontSize: 13,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                        color: isSelected
                            ? Colors.white
                            : (isDark ? Colors.white70 : Colors.black87),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTimeSlotGrid(bool isDark) {
    final slots = [
      '09:00 AM - 10:30 AM',
      '12:00 PM - 01:30 PM',
      '03:00 PM - 04:30 PM',
      '05:00 PM - 06:30 PM',
    ];
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 2.8,
      ),
      itemCount: slots.length,
      itemBuilder: (context, index) {
        final slot = slots[index];
        final isSelected = _selectedTimeSlot == slot;
        return AnimatedContainer(
          duration: Motion.duration(context, const Duration(milliseconds: 200)),
          decoration: BoxDecoration(
            gradient: isSelected
                ? const LinearGradient(
                    colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  )
                : null,
            color: isSelected
                ? null
                : (isDark ? TeknoyTheme.darkSurface : Colors.white),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? TeknoyTheme.citGold
                  : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
              width: isSelected ? 1.8 : 1.2,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: TeknoyTheme.citMaroon.withValues(alpha: 0.25),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _selectedTimeSlot = slot);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 14,
                      color: isSelected
                          ? TeknoyTheme.citGold
                          : (isDark ? Colors.white38 : Colors.black38),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        slot,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 11.5,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          color: isSelected
                              ? Colors.white
                              : (isDark ? Colors.white.withValues(alpha: 0.9) : Colors.black87),
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  GcashAvailability _gcashAvailability() {
    final sellerIds = _checkoutItems.map((i) => i.product.sellerId).toSet();
    return combineGcashAvailability(
      sellerIds.map((id) => ref.watch(sellerAcceptsGcashProvider(id))),
    );
  }

  Widget _buildPaymentMethodSelector(bool isDark) {
    final gcash = _gcashAvailability();
    final gcashBlocked = gcash != GcashAvailability.available;
    if (gcashBlocked && _selectedPaymentMethod == 'GCash') {
      // Never leave an unavailable method selected.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _selectedPaymentMethod = 'Cash on Pickup');
      });
    }
    final isCash = _selectedPaymentMethod == 'Cash on Pickup';
    final isGcash = _selectedPaymentMethod == 'GCash' && !gcashBlocked;

    return Column(
      children: [
        // Cash on Pickup Card
        AnimatedContainer(
          duration: Motion.duration(context, const Duration(milliseconds: 200)),
          decoration: BoxDecoration(
            color: isCash
                ? (isDark ? const Color(0xFF1F0F12) : const Color(0xFFFFF8F7))
                : (isDark ? TeknoyTheme.darkSurface : Colors.white),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isCash
                  ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                  : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
              width: isCash ? 1.8 : 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: isCash
                    ? TeknoyTheme.citMaroon.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: isDark ? 0.1 : 0.02),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _selectedPaymentMethod = 'Cash on Pickup');
              },
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: isCash
                            ? const LinearGradient(
                                colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              )
                            : null,
                        color: isCash
                            ? null
                            : (isDark ? TeknoyTheme.darkBorder : const Color(0xFFF1F1F4)),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.payments_rounded,
                        color: isCash ? TeknoyTheme.citGold : (isDark ? Colors.white70 : Colors.black87),
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                'Cash on Pickup',
                                style: TextStyle(
                                  fontFamily: 'Outfit',
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  color: isDark ? Colors.white : Colors.black87,
                                ),
                              ),
                              const SizedBox(width: 8),
                              // Legible, high-contrast Recommended Badge
                              // Light: citMaroonDark text on gold fill (8.22:1 AAA)
                              // Dark: citGold text on dark warm fill (8.5:1 AAA)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? const Color(0xFF251C12)
                                      : TeknoyTheme.citGold.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: TeknoyTheme.citGold.withValues(alpha: 0.45),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  'RECOMMENDED',
                                  style: TextStyle(
                                    fontFamily: 'Outfit',
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroonDark,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Pay with exact physical cash upon verifying goods at the campus landmark.',
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 11.5,
                              color: isDark ? Colors.white60 : Colors.black54,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isCash
                            ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                            : Colors.transparent,
                        border: Border.all(
                          color: isCash
                              ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                              : (isDark ? Colors.white38 : Colors.black26),
                          width: 2,
                        ),
                      ),
                      child: isCash
                          ? Icon(
                              Icons.check,
                              size: 14,
                              color: isDark ? Colors.black : Colors.white,
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),

        // GCash Card (disabled when the seller has no GCash payout number)
        Opacity(
          opacity: gcashBlocked ? 0.5 : 1,
          child: AnimatedContainer(
          duration: Motion.duration(context, const Duration(milliseconds: 200)),
          decoration: BoxDecoration(
            color: isGcash
                ? (isDark ? const Color(0xFF1F0F12) : const Color(0xFFFFF8F7))
                : (isDark ? TeknoyTheme.darkSurface : Colors.white),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isGcash
                  ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                  : (isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder),
              width: isGcash ? 1.8 : 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: isGcash
                    ? TeknoyTheme.citMaroon.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: isDark ? 0.1 : 0.02),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: gcashBlocked
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() => _selectedPaymentMethod = 'GCash');
                    },
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: isGcash
                            ? const LinearGradient(
                                colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              )
                            : null,
                        color: isGcash
                            ? null
                            : (isDark ? TeknoyTheme.darkBorder : const Color(0xFFF1F1F4)),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.account_balance_wallet_rounded,
                        color: isGcash ? TeknoyTheme.citGold : (isDark ? Colors.white70 : Colors.black87),
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'GCash Transfer',
                            style: TextStyle(
                              fontFamily: 'Outfit',
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            switch (gcash) {
                              GcashAvailability.sellerNotSetUp =>
                                "This seller hasn't set up GCash payouts yet — Cash on Pickup only.",
                              GcashAvailability.checking => 'Checking if this seller accepts GCash…',
                              GcashAvailability.available =>
                                'Direct e-wallet payment. Seller verification and reference receipt required.',
                            },
                            key: const ValueKey('gcash-subtitle'),
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 11.5,
                              color: isDark ? Colors.white60 : Colors.black54,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isGcash
                            ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                            : Colors.transparent,
                        border: Border.all(
                          color: isGcash
                              ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                              : (isDark ? Colors.white38 : Colors.black26),
                          width: 2,
                        ),
                      ),
                      child: isGcash
                          ? Icon(
                              Icons.check,
                              size: 14,
                              color: isDark ? Colors.black : Colors.white,
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ),

        // GCash Warning / Info Drawer
        if (isGcash) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1B2B1E) : Colors.green.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: Colors.green.withValues(alpha: 0.35),
                width: 1.2,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.lock_outline_rounded,
                  color: Colors.green,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'GCash Payment Hold: Once the seller accepts this deal, you will pay via PayMongo. Your funds are secured by TeknoyCart and only released to the seller after your campus meetup handoff.',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white70 : const Color(0xFF1B5E20),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPriceFinalizer(bool isDark) {
    final int totalUnits = _checkoutItems.fold<int>(0, (sum, item) => sum + item.quantity);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: BoxDecoration(
        color: isDark ? TeknoyTheme.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: TeknoyTheme.citGold.withValues(alpha: 0.35),
          width: 1.4,
        ),
        boxShadow: [
          BoxShadow(
            color: TeknoyTheme.citMaroon.withValues(alpha: isDark ? 0.15 : 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total Payable',
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : TeknoyTheme.citMaroonDark,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _agreedPrice != null && _checkoutItems.isNotEmpty && _agreedPrice! < _checkoutItems.first.product.price
                      ? '$totalUnits ${totalUnits == 1 ? 'item' : 'items'} • 🤝 Tawad Deal (Save ₱${(_checkoutItems.first.product.price - _agreedPrice!).toStringAsFixed(2)})'
                      : '$totalUnits ${totalUnits == 1 ? 'item' : 'items'} total • ${widget.isPreorder ? 'Pay upon batch handoff' : 'Pay upon meetup handoff'}',
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 11,
                    color: _agreedPrice != null
                        ? (isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon)
                        : (isDark ? Colors.white54 : Colors.black54),
                    fontWeight: _agreedPrice != null ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // Contrast WCAG AAA compliant price with responsive text scaling:
          // citGold in dark mode (9.77:1), citMaroon in light mode (10.95:1)
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                '₱${_totalPrice.toStringAsFixed(2)}',
                style: TextStyle(
                  fontFamily: 'Outfit',
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                  color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReservationToggle(bool isDark) {
    if (_isLoadingInventory) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isDark ? TeknoyTheme.darkSurface : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder,
          ),
        ),
        child: const Center(
          child: CircularProgressIndicator(strokeWidth: 2, color: TeknoyTheme.citMaroon),
        ),
      );
    }

    final isReservation = _isAnyItemReservation;

    final String title;
    final String subtitle;
    final IconData icon;
    final Color accentColor;

    if (widget.isPreorder) {
      title = 'Pre-Order Batch Fulfillment';
      subtitle = 'Prepared on demand by seller. In-app chat updates when ready for campus pickup.';
      icon = Icons.hourglass_top_rounded;
      accentColor = TeknoyTheme.citGold;
    } else if (isReservation) {
      title = 'Automatic Stock Reservation';
      subtitle = 'One or more items are out of stock. Held until restock or seller handoff.';
      icon = Icons.schedule_rounded;
      accentColor = TeknoyTheme.warning;
    } else {
      title = 'Campus Meetup Stock Hold';
      subtitle = '1 on-hand unit held for 24 hours until verified campus meetup handoff.';
      icon = Icons.verified_rounded;
      accentColor = TeknoyTheme.citGold;
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? TeknoyTheme.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: accentColor.withValues(alpha: 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.1 : 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon,
              color: accentColor,
              size: 22,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 11.5,
                    color: isDark ? Colors.white60 : Colors.black54,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isPageLoading = _isLoadingInventory;

    return Scaffold(
      backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBg,
      appBar: AppBar(
        backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBg,
        elevation: 0,
        title: Column(
          children: [
            Text(
              widget.isPreorder ? 'Confirm Pre-Order' : 'Confirm P2P Deal',
              style: const TextStyle(
                fontFamily: 'Outfit',
                fontWeight: FontWeight.bold,
                fontSize: 19,
              ),
            ),
            Text(
              widget.isPreorder ? 'Batch Production Handoff' : 'CIT-U Campus Handshake',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 11,
                color: isDark ? Colors.white54 : Colors.black45,
              ),
            ),
          ],
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 24.0),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.isPreorder) ...[
                _buildPreorderHeroBanner(isDark),
                const SizedBox(height: 18),
              ],
              if (_agreedPrice != null) ...[
                _buildTawadDealHeroBanner(isDark),
                const SizedBox(height: 18),
              ],
              if (_hasUnhonouredNegotiatedPrice) ...[
                _buildNegotiatedPriceNotice(isDark),
                const SizedBox(height: 18),
              ],
              _buildProductSpotlightCard(isDark),
              const SizedBox(height: 28),

              // Pickup Landmark Header & Horizontal List
              CheckoutSectionHeader(
                icon: Icons.location_on_rounded,
                title: 'Pickup Landmark',
                subtitle: 'Select an approved CIT-U campus meetup location',
                isDark: isDark,
              ),
              const SizedBox(height: 14),

              SizedBox(
                height: 160,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _landmarks.length,
                  itemBuilder: (context, index) {
                    final landmark = _landmarks[index];
                    final isSelected = _selectedLocation == landmark.name;
                    return _buildLandmarkCard(landmark, isSelected, isDark);
                  },
                ),
              ),
              const SizedBox(height: 28),

              // Availability / Schedule Header
              CheckoutSectionHeader(
                icon: widget.isPreorder ? Icons.access_time_filled_rounded : Icons.calendar_month_rounded,
                title: widget.isPreorder ? 'Campus Availability Hours' : 'Suggested Schedule',
                subtitle: widget.isPreorder
                    ? 'Indicate when you are generally on campus between classes'
                    : 'Choose your desired pickup day and meetup time window',
                isDark: isDark,
              ),
              const SizedBox(height: 14),

              if (widget.isPreorder) ...[
                _buildPreorderScheduleClarification(isDark),
                const SizedBox(height: 14),
              ] else ...[
                _buildDayChips(isDark),
                const SizedBox(height: 14),
              ],
              _buildTimeSlotGrid(isDark),
              const SizedBox(height: 28),

              // Reservation status banner
              _buildReservationToggle(isDark),
              const SizedBox(height: 28),

              // Payment Method Header & Cards
              CheckoutSectionHeader(
                icon: Icons.account_balance_wallet_rounded,
                title: 'Payment Method',
                subtitle: 'Choose physical cash at meetup or direct GCash transfer',
                isDark: isDark,
              ),
              const SizedBox(height: 14),
              _buildPaymentMethodSelector(isDark),
              const SizedBox(height: 28),

              // Price Summary Header & Finalizer Card
              CheckoutSectionHeader(
                icon: Icons.payments_rounded,
                title: 'Order Summary',
                subtitle: 'Review total price prior to deal logging',
                isDark: isDark,
              ),
              const SizedBox(height: 14),
              _buildPriceFinalizer(isDark),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Container(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: isDark ? TeknoyTheme.darkSurface : Colors.white,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
              blurRadius: 16,
              offset: const Offset(0, -4),
            ),
          ],
          border: Border(
            top: BorderSide(
              color: isDark ? TeknoyTheme.darkBorder : TeknoyTheme.lightBorder,
              width: 1,
            ),
          ),
        ),
        child: Row(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Total Payable',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 11, color: Colors.grey),
                ),
                Text(
                  '₱${_totalPrice.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontFamily: 'Outfit',
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: isDark ? TeknoyTheme.citGold : TeknoyTheme.citMaroon,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [TeknoyTheme.citMaroon, TeknoyTheme.citMaroonLight],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: TeknoyTheme.citMaroon.withValues(alpha: 0.35),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ElevatedButton.icon(
                  key: const Key('checkout-confirm-deal-btn'),
                  onPressed: (_isSubmitting || isPageLoading) ? null : _submitCheckout,
                  icon: (_isSubmitting || isPageLoading)
                      ? const SizedBox.shrink()
                      : Icon(
                          widget.isPreorder ? Icons.assignment_turned_in_rounded : Icons.handshake_rounded,
                          size: 18,
                          color: TeknoyTheme.citGold,
                        ),
                  label: (_isSubmitting || isPageLoading)
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : Text(
                          widget.isPreorder ? 'Confirm Pre-Order' : 'Confirm Meetup Deal',
                          style: const TextStyle(
                            fontFamily: 'Outfit',
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.3,
                            color: Colors.white,
                          ),
                        ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.transparent,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
