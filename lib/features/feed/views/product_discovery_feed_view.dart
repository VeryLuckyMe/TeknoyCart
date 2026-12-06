import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:teknoycart/core/theme.dart';
import 'package:teknoycart/core/widgets/navigation_drawer.dart';
import 'package:teknoycart/core/supabase_client.dart';
import 'package:teknoycart/features/chat/providers/chat_provider.dart';
import 'package:teknoycart/features/chat/views/inbox_view.dart';
import 'package:teknoycart/features/checkout/views/order_history_view.dart';
import 'package:teknoycart/features/checkout/providers/cart_provider.dart';
import 'package:teknoycart/features/checkout/views/cart_view.dart';
import 'package:teknoycart/features/feed/providers/product_provider.dart';
import 'package:teknoycart/core/providers/notification_provider.dart';
import 'package:teknoycart/core/services/wishlist_service.dart';
import 'package:teknoycart/core/test_env/test_env.dart';
import 'package:teknoycart/features/auth/models/profile.dart';
import 'package:teknoycart/features/auth/providers/auth_provider.dart';
import 'package:teknoycart/features/auth/views/seller_kyc_verification_view.dart';
import 'tabs/browse_tab.dart';
import 'tabs/sell_tab.dart';
import 'tabs/profile_tab.dart';
import 'notifications_view.dart';
import 'package:teknoycart/core/providers/order_badge_provider.dart';
import 'wishlist_view.dart';

// Export for compatibility with other modules & tests
export 'tabs/profile_tab.dart' show userCompletedDealsCountProvider, TextStyles;

/// Product Discovery Feed representing Figma Node 1:39.
/// Main marketplace landing hub for listing, browsing, and searching products.
/// Modularized into BrowseTab, SellTab, and ProfileTab (HIGH-04).
class ProductDiscoveryFeedView extends ConsumerStatefulWidget {
  final int initialTab;

  const ProductDiscoveryFeedView({
    super.key,
    this.initialTab = 0,
  });

  @override
  ConsumerState<ProductDiscoveryFeedView> createState() => _ProductDiscoveryFeedViewState();
}

class _ProductDiscoveryFeedViewState extends ConsumerState<ProductDiscoveryFeedView> {
  late int _activeTab;
  StreamSubscription<AuthState>? _recoverySub;
  late final Set<int> _loadedTabs = {_activeTab};
  final Map<int, Widget> _cachedTabs = {};
  bool _didAutoRoutePendingSeller = false;

  void _onTabSelected(int index) {
    HapticFeedback.selectionClick();
    if (_activeTab == index) {
      if (index == 0) {
        ref.read(productsListNotifierProvider.notifier).refresh();
      }
      return;
    }
    setState(() {
      _activeTab = index;
      _loadedTabs.add(index);
    });
    ref.read(ordersTabVisibleProvider.notifier).state = index == 3;
    if (index == 3) ref.read(orderBadgeProvider.notifier).refresh();
  }

  Widget _getTabWidget(int index) {
    if (_cachedTabs.containsKey(index)) return _cachedTabs[index]!;
    Widget tab;
    switch (index) {
      case 0:
        tab = const BrowseTab();
        break;
      case 1:
        tab = InboxView(embedded: true, onNavigateTab: _onTabSelected);
        break;
      case 2:
        tab = SellTab(onNavigateTab: _onTabSelected);
        break;
      case 3:
        tab = OrderHistoryView(embedded: true, onNavigateTab: _onTabSelected);
        break;
      case 4:
        tab = ProfileTab(onNavigateTab: _onTabSelected);
        break;
      default:
        tab = const SizedBox.shrink();
    }
    _cachedTabs[index] = tab;
    return tab;
  }

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _loadedTabs.add(_activeTab);

    if (!isFlutterTestEnvironment) {
      _recoverySub = SupabaseConfig.client.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.passwordRecovery) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _showSetNewPasswordSheet();
            }
          });
        }
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final uri = Uri.base;
      if (uri.fragment.contains('type=recovery') || uri.queryParameters['type'] == 'recovery') {
        if (mounted) {
          _showSetNewPasswordSheet();
        }
      }
    });
  }

  @override
  void dispose() {
    _recoverySub?.cancel();
    super.dispose();
  }

  void _showSetNewPasswordSheet() {
    final passCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
            decoration: BoxDecoration(
              color: isDark ? TeknoyTheme.darkSurface : Colors.white,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: isDark ? Colors.white24 : Colors.black12,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'Set New Password',
                  style: TextStyle(fontFamily: 'Outfit', fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  'Please enter your new password below.',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: isDark ? Colors.white60 : Colors.black54),
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'New Password',
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () async {
                    final newPass = passCtrl.text.trim();
                    if (newPass.length < 12) {
                      HapticFeedback.mediumImpact();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Password must be at least 12 characters.'),
                        ),
                      );
                      return;
                    }
                    Navigator.pop(ctx);
                    try {
                      await SupabaseConfig.client.auth.updateUser(UserAttributes(password: newPass));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Password updated successfully!')),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(e.toString())),
                        );
                      }
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: TeknoyTheme.citMaroon,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('Update Password', style: TextStyle(fontFamily: 'Outfit', fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showNotificationsSheet(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NotificationsView(
          onNavigateTab: (idx) => _onTabSelected(idx),
        ),
      ),
    );
  }

  Widget _buildActiveTabBody(BuildContext context) {
    return IndexedStack(
      index: _activeTab,
      children: List.generate(5, (index) {
        if (!_loadedTabs.contains(index)) {
          return const SizedBox.shrink();
        }
        return _getTabWidget(index);
      }),
    );
  }

  Widget _buildBottomNavItem(
    BuildContext context, {
    required IconData icon,
    IconData? activeIcon,
    required String label,
    required bool isActive,
    bool isActionFocus = false,
    bool hasBadge = false,
    int? badgeCount,
    VoidCallback? onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeColor = isDark ? const Color(0xFFFF8585) : TeknoyTheme.citMaroon;
    final inactiveColor = isDark ? Colors.white54 : const Color(0xFF757575);
    final currentIcon = (isActive && activeIcon != null) ? activeIcon : icon;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(24),
      splashColor: TeknoyTheme.citMaroon.withValues(alpha: 0.12),
      highlightColor: Colors.transparent,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.symmetric(
          horizontal: isActive ? 13 : 9,
          vertical: 7,
        ),
        decoration: BoxDecoration(
          color: isActive
              ? (isDark
                  ? const Color(0xFF350E14)
                  : TeknoyTheme.citMaroon.withValues(alpha: 0.10))
              : Colors.transparent,
          borderRadius: BorderRadius.circular(24),
          border: isActive
              ? Border.all(
                  color: isDark
                      ? TeknoyTheme.citMaroon.withValues(alpha: 0.70)
                      : TeknoyTheme.citMaroon.withValues(alpha: 0.22),
                  width: 1.2,
                )
              : null,
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: TeknoyTheme.citMaroon.withValues(alpha: isDark ? 0.45 : 0.18),
                    blurRadius: 14,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: isActive ? 1.12 : 1.0,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutBack,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    currentIcon,
                    size: 21,
                    color: isActive ? activeColor : inactiveColor,
                  ),
                  if (hasBadge)
                    Positioned(
                      top: -3,
                      right: badgeCount != null && badgeCount > 0 ? -6 : -2,
                      child: Container(
                        padding: badgeCount != null && badgeCount > 0
                            ? const EdgeInsets.symmetric(horizontal: 4, vertical: 1)
                            : EdgeInsets.zero,
                        decoration: BoxDecoration(
                          color: const Color(0xFFD90429),
                          borderRadius: badgeCount != null && badgeCount > 0
                              ? BorderRadius.circular(8)
                              : null,
                          shape: badgeCount != null && badgeCount > 0
                              ? BoxShape.rectangle
                              : BoxShape.circle,
                          border: Border.all(
                            color: isDark ? TeknoyTheme.darkBg : Colors.white,
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFD90429).withValues(alpha: 0.4),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                        constraints: BoxConstraints(
                          minWidth: badgeCount != null && badgeCount > 0 ? 14 : 8,
                          minHeight: badgeCount != null && badgeCount > 0 ? 14 : 8,
                        ),
                        child: badgeCount != null && badgeCount > 0
                            ? Text(
                                badgeCount > 99 ? '99+' : '$badgeCount',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.bold,
                                  height: 1.1,
                                ),
                                textAlign: TextAlign.center,
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              alignment: Alignment.centerLeft,
              child: isActive
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(width: 6),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'Inter',
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.2,
                                color: activeColor,
                              ),
                            ),
                            const SizedBox(height: 2),
                            // TikTok-inspired animated accent bar
                            Container(
                              height: 2,
                              width: 14,
                              decoration: BoxDecoration(
                                color: activeColor,
                                borderRadius: BorderRadius.circular(1),
                                boxShadow: [
                                  BoxShadow(
                                    color: TeknoyTheme.citMaroon.withValues(alpha: 0.6),
                                    blurRadius: 3,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNonCituKycGate(BuildContext context, Profile authState, bool isDark) {
    final storeLabel = (authState.storeName != null && authState.storeName!.trim().isNotEmpty)
        ? authState.storeName!.trim()
        : authState.username;
    return Scaffold(
      backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBgAlt,
      appBar: AppBar(
        toolbarHeight: 54.0,
        backgroundColor: isDark ? TeknoyTheme.darkSurface : Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: TeknoyTheme.citMaroon.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.verified_user_rounded,
                color: TeknoyTheme.citMaroon,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Mandatory Seller Verification',
                    style: TextStyle(
                      fontFamily: 'Outfit',
                      fontWeight: FontWeight.w800,
                      fontSize: 15.5,
                      color: TeknoyTheme.citMaroon,
                    ),
                  ),
                  Text(
                    '$storeLabel · ${authState.email}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 11,
                      color: isDark ? Colors.white60 : Colors.black54,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await ref.read(authNotifierProvider.notifier).logout();
            },
            icon: const Icon(Icons.logout_rounded, size: 16, color: TeknoyTheme.citMaroon),
            label: const Text(
              'Sign Out',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: TeknoyTheme.citMaroon,
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.14 : 0.18),
              border: Border(
                bottom: BorderSide(
                  color: TeknoyTheme.citGold.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.shield_outlined,
                  size: 18,
                  color: TeknoyTheme.citMaroon,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'External store email detected (${authState.email}). To protect CIT-U students, please upload your CIT-U ID & Selfie (or Org Permit) and wait for Admin approval before entering TeknoyCart.',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 11.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white.withValues(alpha: 0.9) : const Color(0xFF3A1D22),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: SellerKYCVerificationView(
              userId: authState.id,
              initialSellerType: authState.sellerType ?? 'STUDENT',
              onVerificationSubmitted: () => setState(() {}),
              onRefreshStatus: () async {
                await ref.read(authNotifierProvider.notifier).refreshProfile();
                if (mounted) setState(() {});
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final unreadChatCount = ref.watch(unreadChatCountProvider);
    final orderBadgeTotal = ref.watch(orderBadgeProvider).total;
    final authProfile = ref.watch(authStateProvider).valueOrNull;

    // Security Gate: Non-@cit.edu Seller accounts (e.g. @gmail.com for Department/Org or personal store)
    // must complete and pass Seller KYC before accessing the marketplace feed/chat/orders.
    if (authProfile != null && authProfile.requiresKycLock) {
      return _buildNonCituKycGate(context, authProfile, isDark);
    }

    // UX Auto-Route: If a @cit.edu student signed up with role == 'SELLER' and is still unverified,
    // automatically open the Sell tab (Step 2: ID & Selfie upload) once on initial load so they
    // immediately see the KYC verification flow instead of thinking registration is already complete.
    if (authProfile != null &&
        authProfile.isPendingSeller &&
        !_didAutoRoutePendingSeller &&
        widget.initialTab == 0) {
      _didAutoRoutePendingSeller = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _activeTab == 0) {
          _onTabSelected(2);
        }
      });
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: isDark ? TeknoyTheme.darkBg : TeknoyTheme.lightBgAlt,
      appBar: AppBar(
        toolbarHeight: 46.0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        leading: Builder(
          builder: (context) {
            return IconButton(
              icon: Icon(
                Icons.menu_rounded,
                color: isDark ? Colors.white : TeknoyTheme.citMaroon,
              ),
              onPressed: () => Scaffold.of(context).openDrawer(),
              tooltip: 'Navigation Drawer',
            );
          },
        ),
        title: Text(
          _activeTab == 0
              ? 'TeknoyCart'
              : _activeTab == 1
                  ? 'Messages'
                  : _activeTab == 2
                      ? 'Sell Items'
                      : _activeTab == 3
                          ? 'My Orders'
                          : 'Wildcat Profile',
          style: TextStyle(
            fontFamily: 'Outfit',
            fontWeight: FontWeight.w800,
            fontSize: 21,
            letterSpacing: -0.5,
            color: isDark ? Colors.white : TeknoyTheme.citMaroon,
          ),
        ),
        centerTitle: true,
        actions: [
          // ── 0. Saved Wishlist Action ──
          Consumer(
            builder: (context, ref, child) {
              final favCount = ref.watch(wishlistCountProvider);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    icon: Icon(
                      favCount > 0 ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                      color: favCount > 0
                          ? const Color(0xFFD90429)
                          : (isDark ? Colors.white70 : TeknoyTheme.citMaroonMuted),
                      size: 22,
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const WishlistView(),
                        ),
                      );
                    },
                    tooltip: 'Saved Wishlist',
                  ),
                  if (favCount > 0)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD90429),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isDark ? TeknoyTheme.darkBg : Colors.white,
                            width: 1.5,
                          ),
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Text(
                          '$favCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),

          // ── 1. Shopping Cart Action ──
          Consumer(
            builder: (context, ref, child) {
              final cart = ref.watch(cartProvider);
              final itemCount = cart.fold<int>(0, (sum, item) => sum + item.quantity);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    icon: Icon(
                      Icons.shopping_cart_outlined,
                      color: isDark ? Colors.white70 : TeknoyTheme.citMaroonMuted,
                      size: 22,
                    ),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const CartView(),
                        ),
                      );
                    },
                    tooltip: 'Shopping Cart',
                  ),
                  if (itemCount > 0)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD90429),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isDark ? TeknoyTheme.darkBg : Colors.white,
                            width: 1.5,
                          ),
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Text(
                          '$itemCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),

          // ── 2. Notification Action ──
          Consumer(
            builder: (context, ref, child) {
              final unreadCount = ref.watch(unreadNotificationCountProvider);
              final hasUnreadNotifications = unreadCount > 0;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    icon: Icon(
                      hasUnreadNotifications
                          ? Icons.notifications_rounded
                          : Icons.notifications_outlined,
                      color: isDark
                          ? (hasUnreadNotifications ? TeknoyTheme.citGold : Colors.white70)
                          : (hasUnreadNotifications ? TeknoyTheme.citMaroon : TeknoyTheme.citMaroonMuted),
                      size: 22,
                    ),
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      _showNotificationsSheet(context);
                    },
                    tooltip: 'Notifications',
                  ),
                  if (hasUnreadNotifications)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFD90429),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isDark ? TeknoyTheme.darkBg : Colors.white,
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFD90429).withValues(alpha: 0.4),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 16,
                          minHeight: 16,
                        ),
                        child: Text(
                          '$unreadCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
      drawer: TeknoyNavigationDrawer(
        onSelectTab: _onTabSelected,
        currentTabIndex: _activeTab,
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.22, 1.0],
            colors: isDark
                ? [
                    const Color(0xFF1A1A22),
                    const Color(0xFF14141A),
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
            child: _buildActiveTabBody(context),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          height: 66,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: isDark ? TeknoyTheme.darkBg : Colors.white,
            border: Border(
              top: BorderSide(
                color: isDark ? TeknoyTheme.darkDivider : Colors.grey.withValues(alpha: 0.2),
                width: 1,
              ),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
            _buildBottomNavItem(
              context,
              icon: Icons.home_outlined,
              activeIcon: Icons.home_rounded,
              label: 'Home',
              isActive: _activeTab == 0,
              onTap: () => _onTabSelected(0),
            ),
            _buildBottomNavItem(
              context,
              icon: Icons.forum_outlined,
              activeIcon: Icons.forum_rounded,
              label: 'Messages',
              isActive: _activeTab == 1,
              hasBadge: unreadChatCount > 0,
              badgeCount: unreadChatCount,
              onTap: () => _onTabSelected(1),
            ),
            _buildBottomNavItem(
              context,
              icon: Icons.add_circle_outline_rounded,
              activeIcon: Icons.add_circle_rounded,
              label: 'Sell',
              isActive: _activeTab == 2,
              isActionFocus: true,
              onTap: () => _onTabSelected(2),
            ),
            _buildBottomNavItem(
              context,
              icon: Icons.receipt_long_outlined,
              activeIcon: Icons.receipt_long_rounded,
              label: 'Orders',
              isActive: _activeTab == 3,
              hasBadge: orderBadgeTotal > 0,
              badgeCount: orderBadgeTotal,
              onTap: () => _onTabSelected(3),
            ),
            _buildBottomNavItem(
              context,
              icon: Icons.person_outline_rounded,
              activeIcon: Icons.person_rounded,
              label: 'Profile',
              isActive: _activeTab == 4,
              onTap: () => _onTabSelected(4),
            ),
          ],
        ),
      ),
    ),
  );
}
}
