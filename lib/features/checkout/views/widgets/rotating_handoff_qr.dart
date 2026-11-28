import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:teknoycart/core/config/api_config.dart';
import 'package:teknoycart/core/services/secure_token_service.dart';

/// True when [code] is a signed handover QR token (a JWT: three base64url
/// parts) rather than a plain 6-digit PIN.
bool isHandoffQrToken(String code) =>
    RegExp(r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$')
        .hasMatch(code.trim());

/// A short-lived signed handover token issued by the backend.
class HandoffQrToken {
  const HandoffQrToken({required this.token, required this.ttl});

  final String token;
  final Duration ttl;
}

/// Fetches a fresh handover QR token for the buyer of [orderId].
typedef HandoffQrFetcher = Future<HandoffQrToken> Function(String orderId);

/// Default fetcher: `GET /api/orders/{id}/handoff-qr` on the Spring backend.
Future<HandoffQrToken> fetchHandoffQrToken(String orderId) async {
  final bearer = await SecureTokenService.getBearerToken();
  final response = await http.get(
    Uri.parse('${ApiConfig.ordersUrl}/$orderId/handoff-qr'),
    headers: {if (bearer != null) 'Authorization': 'Bearer $bearer'},
  ).timeout(const Duration(seconds: 20));
  if (response.statusCode >= 400) {
    String message = 'Error ${response.statusCode}';
    try {
      final parsed = jsonDecode(response.body);
      if (parsed is Map && parsed['message'] != null) {
        message = parsed['message'].toString();
      }
    } catch (_) {}
    throw Exception(message);
  }
  final data = jsonDecode(response.body) as Map<String, dynamic>;
  final ttlSeconds = (data['ttlSeconds'] as num?)?.toInt() ?? 60;
  return HandoffQrToken(
    token: data['token'] as String,
    ttl: Duration(seconds: ttlSeconds),
  );
}

/// FR-18 / NFR-07: the buyer's handover QR. It shows a signed token that the
/// server stops accepting after 60 seconds, and swaps in a new one every
/// [refreshInterval], so a screenshot of the code cannot be reused later.
///
/// The 6-digit PIN is shown by the caller underneath as the manual fallback;
/// if the token cannot be loaded this widget says so instead of falling back
/// to a static QR.
class RotatingHandoffQr extends StatefulWidget {
  const RotatingHandoffQr({
    super.key,
    required this.orderId,
    this.size = 160,
    this.refreshInterval = const Duration(seconds: 30),
    this.fetcher = fetchHandoffQrToken,
  });

  final String orderId;
  final double size;
  final Duration refreshInterval;
  final HandoffQrFetcher fetcher;

  @override
  State<RotatingHandoffQr> createState() => _RotatingHandoffQrState();
}

class _RotatingHandoffQrState extends State<RotatingHandoffQr> {
  String? _token;
  DateTime? _nextRefreshAt;
  bool _failed = false;
  bool _loading = false;
  Timer? _refreshTimer;
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _refresh();
    // Drives the "refreshes in Ns" countdown.
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    _refreshTimer?.cancel();
    if (mounted) setState(() => _loading = true);
    Duration next = widget.refreshInterval;
    try {
      final issued = await widget.fetcher(widget.orderId);
      if (!mounted) return;
      // Refresh before the token expires even if the server shortens the TTL.
      final half = issued.ttl ~/ 2;
      if (half < next) next = half;
      setState(() {
        _token = issued.token;
        _failed = false;
      });
    } catch (e) {
      debugPrint('HANDOFF_QR_FETCH_FAILED: $e');
      if (!mounted) return;
      setState(() {
        _token = null;
        _failed = true;
      });
      next = const Duration(seconds: 10);
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _nextRefreshAt = DateTime.now().add(next);
        });
        _refreshTimer = Timer(next, _refresh);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final secondsLeft =
        _nextRefreshAt?.difference(DateTime.now()).inSeconds.clamp(0, 999);

    final Widget body;
    if (_token != null) {
      body = KeyedSubtree(
        key: const Key('handoff_qr_image'),
        // Keyed by token so each rotation rebuilds the QR (and lets tests
        // read which token is on screen).
        child: QrImageView(
          key: ValueKey<String>(_token!),
          data: _token!,
          version: QrVersions.auto,
          size: widget.size,
        ),
      );
    } else if (_failed) {
      body = SizedBox(
        key: const Key('handoff_qr_unavailable'),
        width: widget.size,
        height: widget.size,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_off_rounded, color: Colors.black45, size: 28),
              const SizedBox(height: 6),
              const Text(
                'Secure QR unavailable.\nThe seller can type the PIN below.',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: Colors.black54, height: 1.3),
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: _loading ? null : _refresh,
                style: TextButton.styleFrom(minimumSize: const Size(88, 48)),
                child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      );
    } else {
      // Static placeholder (no endless spinner animation) while the first
      // token loads; the server can take a few seconds to wake up.
      body = SizedBox(
        key: const Key('handoff_qr_loading'),
        width: widget.size,
        height: widget.size,
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.qr_code_2_rounded, color: Colors.black26, size: 56),
            SizedBox(height: 6),
            Text(
              'Loading secure QR…',
              style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: Colors.black45),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: body,
        ),
        if (_token != null && secondsLeft != null) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.autorenew_rounded, size: 14, color: isDark ? Colors.white54 : Colors.black45),
              const SizedBox(width: 4),
              Text(
                'Secure QR • refreshes in ${secondsLeft}s',
                key: const Key('handoff_qr_countdown'),
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 11.5,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
