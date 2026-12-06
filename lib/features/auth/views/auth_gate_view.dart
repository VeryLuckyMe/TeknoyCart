import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/brand.dart';
import '../../../core/theme.dart';
import '../../../core/services/secure_token_service.dart';
import '../providers/auth_provider.dart';
import '../services/auth_service.dart';
import '../utils/auth_redirect.dart';
import '../utils/student_id.dart';
import 'widgets/email_verification_dialog.dart';
import 'widgets/auth_password_sheets.dart';
import 'widgets/auth_login_form.dart';
import 'widgets/auth_register_form.dart';

class AuthGateView extends ConsumerStatefulWidget {
  const AuthGateView({super.key});

  @override
  ConsumerState<AuthGateView> createState() => _AuthGateViewState();
}

class _AuthGateViewState extends ConsumerState<AuthGateView> with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();

  bool _isLoginTab = true;
  int _registerStep = 0;

  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();
  final _studentIdController = TextEditingController();
  final _departmentController = TextEditingController();
  final _storeNameController = TextEditingController();
  final _orgContactController = TextEditingController();

  String _selectedRole = 'BUYER';
  String _selectedSellerType = 'STUDENT';

  late AnimationController _fadeController;
  late Animation<double> _fadeAnim;
  StreamSubscription<AuthState>? _authSubscription;

  int? _attemptsRemaining;
  int? _lockoutSecondsRemaining;
  int _localFailedAttempts = 0;
  Timer? _countdownTimer;

  void _startLockoutCountdown(int seconds, {DateTime? lockUntil}) {
    _countdownTimer?.cancel();
    final expiration = lockUntil ?? DateTime.now().add(Duration(seconds: seconds));
    SecureTokenService.saveLockoutUntil(expiration);
    setState(() {
      _lockoutSecondsRemaining = seconds;
      _attemptsRemaining = 0;
    });
    HapticFeedback.heavyImpact();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_lockoutSecondsRemaining == null || _lockoutSecondsRemaining! <= 1) {
        timer.cancel();
        SecureTokenService.clearLockout();
        setState(() {
          _lockoutSecondsRemaining = null;
          _attemptsRemaining = null;
          _localFailedAttempts = 0;
        });
        HapticFeedback.mediumImpact();
      } else {
        setState(() {
          _lockoutSecondsRemaining = _lockoutSecondsRemaining! - 1;
        });
      }
    });
  }

  Future<void> _restorePersistentLockoutState() async {
    try {
      final lockUntil = await SecureTokenService.getLockoutUntil();
      if (lockUntil != null) {
        final diff = lockUntil.difference(DateTime.now()).inSeconds;
        if (diff > 0) {
          if (mounted) {
            _startLockoutCountdown(diff, lockUntil: lockUntil);
          }
          return;
        } else {
          await SecureTokenService.clearLockout();
        }
      }
      final attempts = await SecureTokenService.getFailedAttempts();
      if (mounted && attempts > 0 && attempts < 5) {
        setState(() {
          _localFailedAttempts = attempts;
          _attemptsRemaining = 5 - attempts;
        });
      }
    } catch (e) {
      debugPrint('RESTORE_LOCKOUT_STATE: $e');
    }
  }

  @override
  void initState() {
    super.initState();
    _restorePersistentLockoutState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: 1.0, // Starts at 1.0 for seamless 0ms transition from SplashView
    );
    _fadeAnim = CurvedAnimation(parent: _fadeController, curve: Curves.easeIn);

    // Listen for password recovery events (when user clicks reset password link in email)
    try {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.passwordRecovery) {
          AuthService.passwordRecoveryPending = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _consumePasswordRecovery();
            }
          });
        }
      });
    } catch (_) {}

    if (AuthService.passwordRecoveryPending) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _consumePasswordRecovery());
    }

    // Check if web URL contains recovery fragment/query
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final uri = Uri.base;

      // Supabase reports an unusable reset link by redirecting back with
      // ?error=access_denied&error_code=otp_expired. Without this the user lands
      // on a blank page and assumes the whole flow is broken.
      final failure = AuthRedirectFailure.parse(uri);
      if (failure != null) {
        _showErrorSnackBar(failure.message);
        return;
      }

      if (uri.fragment.contains('type=recovery') || uri.queryParameters['type'] == 'recovery') {
        AuthService.passwordRecoveryPending = true;
        _consumePasswordRecovery();
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _authSubscription?.cancel();
    _fadeController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    _studentIdController.dispose();
    _departmentController.dispose();
    _storeNameController.dispose();
    _orgContactController.dispose();
    super.dispose();
  }

  void _switchTab(bool isLogin, {String? prefillEmail}) {
    if (_isLoginTab == isLogin) return;
    _fadeController.reverse().then((_) {
      setState(() {
        _isLoginTab = isLogin;
        _registerStep = 0;
        _passwordController.clear();
        _confirmPasswordController.clear();
        _formKey.currentState?.reset();
        if (prefillEmail != null) _emailController.text = prefillEmail;
      });
      _fadeController.forward();
    });
  }

  bool _validateStep(int step) {
    if (step == 0) {
      final isOrg = _selectedRole == 'SELLER' && _selectedSellerType == 'ORG';
      if (!isOrg) {
        if (_firstNameController.text.trim().isEmpty) {
          _showErrorSnackBar('Please enter your first name');
          return false;
        }
        if (_lastNameController.text.trim().isEmpty) {
          _showErrorSnackBar('Please enter your last name');
          return false;
        }
      }
      if (_selectedRole == 'SELLER' && _storeNameController.text.trim().isEmpty) {
        _showErrorSnackBar('Please enter a store name');
        return false;
      }
      return true;
    }

    if (step == 1) {
      if (_selectedRole == 'SELLER' && _selectedSellerType == 'ORG') {
        if (_orgContactController.text.trim().isEmpty) {
          _showErrorSnackBar('Please enter a contact number for your store/organization');
          return false;
        }
        if (_departmentController.text.trim().isEmpty) {
          _showErrorSnackBar('Please select your college/department affiliation');
          return false;
        }
      } else {
        final idTrimmed = _studentIdController.text.trim();
        if (idTrimmed.isEmpty) {
          _showErrorSnackBar('Please enter your ID Number');
          return false;
        }
        // IDs are not uniform (e.g. `111`, `1111`, `1111-11111`, `21-1029-315`),
        // so only the digit count is enforced; dashes are optional.
        if (!StudentIdRules.isValid(idTrimmed)) {
          _showErrorSnackBar(
            'Please enter a valid ID number (3-12 digits, e.g. 111, 1111-11111, or 21-1029-315).',
          );
          return false;
        }
        if (_departmentController.text.trim().isEmpty) {
          _showErrorSnackBar('Please select your department');
          return false;
        }
      }
      return true;
    }

    return true;
  }

  void _showEmailVerifiedSnackBar() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            Icon(Icons.verified_rounded, color: Colors.white, size: 20),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Email verified! Sign in to continue.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 13),
              ),
            ),
          ],
        ),
        backgroundColor: TeknoyTheme.successDark,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 4),
      ),
    );
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 13),
              ),
            ),
          ],
        ),
        backgroundColor: TeknoyTheme.citMaroon,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  Future<void> _submitForm() async {
    FocusScope.of(context).unfocus();

    if (_isLoginTab) {
      if (_lockoutSecondsRemaining != null && _lockoutSecondsRemaining! > 0) {
        _showErrorSnackBar('Account is currently locked. Please wait for the cooldown timer.');
        return;
      }
      if (!_formKey.currentState!.validate()) return;
      try {
        await ref.read(authNotifierProvider.notifier).login(
              email: _emailController.text.trim(),
              password: _passwordController.text,
            );
        _countdownTimer?.cancel();
        await SecureTokenService.clearLockout();
        if (mounted) {
          setState(() {
            _attemptsRemaining = null;
            _lockoutSecondsRemaining = null;
            _localFailedAttempts = 0;
          });
        }
      } catch (e) {
        if (mounted) {
          if (e is AccountLockoutException) {
            if (e.isLocked) {
              final secs = e.remainingSeconds ?? 600;
              _startLockoutCountdown(secs, lockUntil: e.lockUntil);
              _showErrorSnackBar(e.message);
              return;
            } else if (e.attemptsRemaining != null) {
              setState(() {
                _attemptsRemaining = e.attemptsRemaining;
                _localFailedAttempts = 5 - e.attemptsRemaining!;
              });
              SecureTokenService.saveFailedAttempts(_localFailedAttempts);
            }
          }
          // Catch unverified email specifically and open the friendly verification modal immediately
          if (e is UnverifiedEmailException) {
            showDialog(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => EmailVerificationDialog(
                email: e.email,
                fullName: e.fullName,
              ),
            );
            return;
          }
          String msg = e.toString();
          if (msg.contains('EMAIL_UNVERIFIED_PENDING:')) {
            final parts = msg.replaceAll('EMAIL_UNVERIFIED_PENDING:', '').trim().split('|');
            final email = parts.isNotEmpty ? parts[0] : _emailController.text.trim();
            final fullName = parts.length > 1 ? parts[1] : 'Student';
            showDialog(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => EmailVerificationDialog(
                email: email,
                fullName: fullName,
              ),
            );
            return;
          }

          if (msg.contains('attempts remaining')) {
            final match = RegExp(r'(\d+)\s+attempts remaining').firstMatch(msg);
            if (match != null) {
              final remaining = int.tryParse(match.group(1)!);
              if (remaining != null) {
                setState(() {
                  _attemptsRemaining = remaining;
                  _localFailedAttempts = 5 - remaining;
                });
                SecureTokenService.saveFailedAttempts(_localFailedAttempts);
              }
            }
          } else if (msg.contains('Account is temporarily locked') || msg.contains('Account locked') || msg.contains('lockout')) {
            _startLockoutCountdown(600);
            _showErrorSnackBar('Account temporarily locked. Please wait 10 minutes.');
            return;
          } else if (e is! AccountLockoutException) {
            _localFailedAttempts++;
            SecureTokenService.saveFailedAttempts(_localFailedAttempts);
            if (_localFailedAttempts >= 5) {
              _startLockoutCountdown(600);
              _showErrorSnackBar('Account temporarily locked after 5 failed attempts. Please wait 10 minutes.');
              return;
            } else {
              setState(() => _attemptsRemaining = 5 - _localFailedAttempts);
            }
          }

          // UI/UX Pro Max: Select password text for instant correction without touching email
          if (_passwordController.text.isNotEmpty) {
            _passwordController.selection = TextSelection(
              baseOffset: 0,
              extentOffset: _passwordController.text.length,
            );
          }

          if (msg.contains('attempts remaining') || msg.contains('lockout')) {
            msg = msg
                .replaceAll('AuthException: ', '')
                .replaceAll('FormatException: ', '')
                .replaceAll('Exception: ', '')
                .trim();
          } else if (msg.contains('invalid_credentials') ||
              msg.contains('Invalid login credentials') ||
              msg.contains('400')) {
            msg = 'No account found matching these credentials. Please check your email and password, or sign up.';
          } else {
            msg = msg
                .replaceAll('AuthException: ', '')
                .replaceAll('FormatException: ', '')
                .replaceAll('Exception: ', '')
                .trim();
          }
          _showErrorSnackBar(msg);
        }
      }
    } else {
      if (!_validateStep(0) || !_validateStep(1)) return;
      if (!_formKey.currentState!.validate()) {
        // Close the keyboard so the error messages (and the field they belong
        // to) are actually visible instead of hidden behind the IME.
        FocusManager.instance.primaryFocus?.unfocus();
        return;
      }

      if (_passwordController.text != _confirmPasswordController.text) {
        _showErrorSnackBar('Passwords do not match. Please re-enter your password.');
        return;
      }

      try {
        final isOrg = _selectedRole == 'SELLER' && _selectedSellerType == 'ORG';
        final fullName = isOrg
            ? _storeNameController.text.trim()
            : '${_firstNameController.text.trim()} ${_lastNameController.text.trim()}'.trim();
        final signUpResult =
            await ref.read(authNotifierProvider.notifier).register(
              email: _emailController.text.trim(),
              username: fullName,
              password: _passwordController.text,
              role: _selectedRole,
              sellerType: _selectedRole == 'SELLER' ? _selectedSellerType : null,
              studentId: (_selectedRole == 'SELLER' && _selectedSellerType == 'ORG')
                  ? ''
                  : _studentIdController.text.trim(),
              department: _departmentController.text.trim(),
              storeName: _selectedRole == 'SELLER' ? _storeNameController.text.trim() : null,
              orgContact: (_selectedRole == 'SELLER' && _selectedSellerType == 'ORG')
                  ? _orgContactController.text.trim()
                  : null,
            );

        if (mounted) {
          final email = _emailController.text.trim();
          var verified = false;
          await showDialog(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => EmailVerificationDialog(
              email: email,
              fullName: fullName,
              initialDeliveryError: signUpResult.verificationEmailError,
              pollKey: signUpResult.verificationPollKey,
              onVerified: () => verified = true,
            ),
          );
          if (!mounted) return;
          _switchTab(true, prefillEmail: email); // go to login after dialog is dismissed
          if (verified) _showEmailVerifiedSnackBar();
        }
      } catch (e) {
        if (mounted) _showErrorSnackBar(e.toString());
      }
    }
  }

  void _showForgotPasswordSheet() {
    AuthPasswordSheets.showForgotPasswordSheet(
      context: context,
      initialEmail: _emailController.text,
      onPasswordRecoveryVerified: () {
        if (mounted) _showSetNewPasswordSheet();
      },
      onError: (msg) {
        if (mounted) _showErrorSnackBar(msg);
      },
    );
  }

  void _showSetNewPasswordSheet() {
    AuthPasswordSheets.showSetNewPasswordSheet(
      context: context,
      onPasswordUpdated: () {
        if (mounted) _switchTab(true);
      },
      onError: (msg) {
        if (mounted) _showErrorSnackBar(msg);
      },
    );
  }

  void _consumePasswordRecovery() {
    if (!mounted || !AuthService.passwordRecoveryPending) return;
    AuthService.passwordRecoveryPending = false;
    _showSetNewPasswordSheet();
  }


  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authNotifierProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final titleColor = isDark ? Colors.white : const Color(0xFF1D1D1F);
    final subtitleColor = isDark ? Colors.white.withValues(alpha: 0.6) : const Color(0xFF8E8E93);
    final cardBg = isDark ? const Color(0xFF1C1C1E).withValues(alpha: 0.8) : Colors.white.withValues(alpha: 0.85);
    final cardBorder = isDark ? Colors.white.withValues(alpha: 0.12) : const Color(0xFFE5E5EA);

    return Scaffold(
      body: Stack(
        children: [
          // Background Gradient & Glow Spheres
          Positioned.fill(
            child: Container(
              color: isDark ? const Color(0xFF0D0D0F) : const Color(0xFFF2F2F7),
            ),
          ),
          Positioned(
            top: -100,
            right: -80,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: TeknoyTheme.citMaroon.withValues(alpha: isDark ? 0.3 : 0.15),
              ),
            ),
          ),
          Positioned(
            bottom: -80,
            left: -60,
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: TeknoyTheme.citGold.withValues(alpha: isDark ? 0.2 : 0.12),
              ),
            ),
          ),

          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Header Logo & Branding
                    SizedBox(
                      width: 58,
                      height: 58,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isDark ? const Color(0xFFFFF7F2) : TeknoyTheme.citMaroon.withValues(alpha: 0.12),
                              border: isDark
                                  ? Border.all(
                                      color: TeknoyTheme.citGold.withValues(alpha: 0.40),
                                      width: 1.5,
                                    )
                                  : null,
                              boxShadow: isDark
                                  ? [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: 0.20),
                                        blurRadius: 10,
                                        offset: const Offset(0, 3),
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                          const TeknoyLogoImage(size: 32),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'TEKNOYCART',
                      style: TextStyle(
                        fontFamily: 'Outfit',
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                        color: TeknoyTheme.citMaroon,
                        letterSpacing: 2.0,
                      ),
                    ),
                    Text(
                      'CIT-U EXCLUSIVE CAMPUS MARKETPLACE',
                      style: TextStyle(
                        fontFamily: 'Outfit',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: subtitleColor,
                        letterSpacing: 2.0,
                      ),
                    ),
                    const SizedBox(height: 24),

                    // Glassmorphic Form Card
                    ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: cardBorder,
                            width: 1,
                          ),
                        ),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                              child: Form(
                                key: _formKey,
                                child: FadeTransition(
                                  opacity: _fadeAnim,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        _isLoginTab ? 'Welcome Back' : 'Create Account',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontFamily: 'Outfit',
                                          fontSize: 26,
                                          fontWeight: FontWeight.bold,
                                          color: titleColor,
                                          letterSpacing: -0.5,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        _isLoginTab
                                            ? 'Sign in to access student deals.'
                                            : 'Join the premium campus market.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontFamily: 'Inter',
                                          fontSize: 13,
                                          fontWeight: FontWeight.w400,
                                          color: subtitleColor,
                                        ),
                                      ),
                                      const SizedBox(height: 20),


                                      if (_isLoginTab)
                                        AuthLoginForm(
                                          emailController: _emailController,
                                          passwordController: _passwordController,
                                          onForgotPassword: _showForgotPasswordSheet,
                                          onSubmit: _submitForm,
                                          isLoading: authState.isLoading,
                                          attemptsRemaining: _attemptsRemaining,
                                          lockoutSecondsRemaining: _lockoutSecondsRemaining,
                                        )
                                      else
                                        AuthRegisterForm(
                                          firstNameController: _firstNameController,
                                          lastNameController: _lastNameController,
                                          studentIdController: _studentIdController,
                                          departmentController: _departmentController,
                                          storeNameController: _storeNameController,
                                          orgContactController: _orgContactController,
                                          emailController: _emailController,
                                          passwordController: _passwordController,
                                          confirmPasswordController: _confirmPasswordController,
                                          selectedRole: _selectedRole,
                                          selectedSellerType: _selectedSellerType,
                                          onRoleChanged: (role) => setState(() => _selectedRole = role),
                                          onSellerTypeChanged: (type) => setState(() => _selectedSellerType = type),
                                          registerStep: _registerStep,
                                          onStepChanged: (step) => setState(() => _registerStep = step),
                                          onValidateStep: _validateStep,
                                          onSubmit: _submitForm,
                                          isLoading: authState.isLoading,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Sign up / Sign in link below card
                    const SizedBox(height: 12),
                    // A bare GestureDetector on a Text is not recognisable as a
                    // link (no ripple, no pointer cursor, ~25 px tap target).
                    // TextButton also gives button semantics for screen readers.
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          _isLoginTab
                              ? "Don't have an account?"
                              : 'Already have an account?',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 14,
                            fontWeight: FontWeight.w400,
                            color: isDark ? Colors.white.withValues(alpha: 0.7) : Colors.black54,
                          ),
                        ),
                        TextButton(
                          onPressed: () => _switchTab(!_isLoginTab),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.padded,
                            foregroundColor: TeknoyTheme.citMaroon,
                            textStyle: const TextStyle(
                              fontFamily: 'Outfit',
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              decoration: TextDecoration.underline,
                              decorationColor: TeknoyTheme.citMaroon,
                              decorationThickness: 1.4,
                            ),
                          ),
                          child: Text(_isLoginTab ? 'Sign up' : 'Sign in'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
