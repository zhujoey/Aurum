import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:aurum/main_shell.dart';
import 'package:aurum/signup.dart';
import 'package:aurum/quick_play.dart';
import 'package:aurum/auth_service.dart';
import 'package:aurum/language_service.dart';
import 'package:aurum/ui_helpers.dart';

void _showAppSnackBar(BuildContext context, SnackBar snackBar) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      backgroundColor: snackBar.backgroundColor,
      duration: snackBar.duration,
      behavior: SnackBarBehavior.floating,
      content: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => messenger.hideCurrentSnackBar(),
        child: Container(
          color: Colors.transparent,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: snackBar.content,
        ),
      ),
    ),
  );
}

class Login extends StatefulWidget {
  const Login({super.key});

  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _resetEmailController = TextEditingController(); // For the forgot password dialog
  final _authService = AuthService();

  bool _isLoading = false;
  bool _isGoogleSigningIn = false;
  bool _rememberMe = false;

  @override
  void initState() {
    super.initState();
    _loadSavedEmail();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _resetEmailController.dispose();
    super.dispose();
  }

  void _loadSavedEmail() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _emailController.text = prefs.getString('saved_email') ?? '';
      _rememberMe = prefs.getBool('remember_me') ?? false;
    });
  }

  void _saveCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    if (_rememberMe) {
      await prefs.setString('saved_email', _emailController.text.trim());
      await prefs.setBool('remember_me', true);
    } else {
      await prefs.remove('saved_email');
      await prefs.setBool('remember_me', false);
    }
  }

  /// Turns a Firebase sign-in error code into a message that says what to do.
  String _loginErrorMessage(String? code) {
    switch (code) {
      case 'invalid-credential':
      case 'wrong-password':
      case 'user-not-found':
      case 'INVALID_LOGIN_CREDENTIALS':
        return 'Email or password is incorrect. If you signed up with Google, use "Sign in with Google" or tap "Forgot Password?" to set a password.'.tr;
      case 'invalid-email':
        return 'That email address doesn\'t look right. Check for typos or extra spaces.'.tr;
      case 'user-disabled':
        return 'This account has been disabled. Contact the app admin.'.tr;
      case 'too-many-requests':
        return 'Too many attempts. Wait a few minutes, or tap "Forgot Password?" to reset it.'.tr;
      case 'network-request-failed':
        return 'No internet connection. Check Wi-Fi/data (on the emulator, check its network) and try again.'.tr;
      case 'operation-not-allowed':
        return 'Email sign-in is turned off for this app (Firebase console → Authentication → Sign-in method).'.tr;
      default:
        return '${"Login failed".tr} (${code ?? "unknown"}). ${"Please try again.".tr}';
    }
  }

  void _handleLogin() async {
    if (_formKey.currentState!.validate()) {
      setState(() => _isLoading = true);

      // Force session reset on fresh login
      _authService.resetSessionId();

      final user = await _authService.signIn(
        _emailController.text.trim(),
        _passwordController.text.trim(),
      );

      if (user != null) {
        _saveCredentials();
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => const MainShell()),
        );
      } else {
        if (!mounted) return;
        setState(() => _isLoading = false);
        _showAppSnackBar(context, 
          SnackBar(
            content: Text(_loginErrorMessage(_authService.lastSignInErrorCode)),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    }
  }

  void _handleGoogleSignIn() async {
    setState(() {
      _isLoading = true;
      _isGoogleSigningIn = true;
    });
    try {
      // Force session reset on fresh login
      _authService.resetSessionId();

      final user = await _authService.signInWithGoogle();
      
      if (user != null) {
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => const MainShell()),
        );
      } else {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _isGoogleSigningIn = false;
        });
        _showAppSnackBar(context, 
          SnackBar(content: Text('Google Sign-In was cancelled or failed.'.tr)),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _isGoogleSigningIn = false;
      });
      _showAppSnackBar(context, 
        SnackBar(content: Text('Error: ${e.toString()}'.tr)),
      );
    }
  }

  // The "Forgot Password" Dialog
  void _showForgotPasswordDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Reset Password'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Enter your email and we\'ll send you a reset link.'.tr),
            const SizedBox(height: 16),
            TextField(
              controller: _resetEmailController,
              decoration: InputDecoration(
                labelText: 'Email'.tr,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () async {
              final email = _resetEmailController.text.trim();
              if (email.isNotEmpty) {
                try {
                  await _authService.sendPasswordReset(email);
                  if (!context.mounted) return;
                  Navigator.pop(context);
                  _showAppSnackBar(context, 
                    SnackBar(content: Text('Reset link sent! Check your email.'.tr)),
                  );
                } catch (e) {
                  _showAppSnackBar(context, 
                    SnackBar(content: Text('Error: ${e.toString()}')),
                  );
                }
              }
            },
            child: Text('Send Link'.tr),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(24.0),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Center(
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!_isGoogleSigningIn) ...[
                          Image.asset(
                            Theme.of(context).brightness == Brightness.dark
                                ? 'assets/logo_dark.png'
                                : 'assets/logo_light.png',
                            height: 220,
                            errorBuilder: (context, error, stackTrace) {
                              return Image.asset('assets/logo_light.png', height: 220);
                            },
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Aurum',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 32,
                              fontWeight: FontWeight.bold,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 32),
                        ],
                        TextFormField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(
                            labelText: 'Email'.tr,
                            prefixIcon: const Icon(Icons.email),
                            border: const OutlineInputBorder(),
                          ),
                          validator: (value) => value!.isEmpty ? 'Please enter your email'.tr : null,
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _passwordController,
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: 'Password'.tr,
                            prefixIcon: const Icon(Icons.lock),
                            border: const OutlineInputBorder(),
                          ),
                          validator: (value) => value!.isEmpty ? 'Please enter your password'.tr : null,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Checkbox(
                                  value: _rememberMe,
                                  onChanged: (value) => setState(() => _rememberMe = value ?? false),
                                ),
                                Text('Remember Me'.tr),
                              ],
                            ),
                            TextButton(
                              onPressed: _showForgotPasswordDialog,
                              child: Text('Forgot Password?'.tr),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        _isLoading 
                          ? const Center(child: SmoothSpinner())
                          : ElevatedButton(
                              onPressed: _handleLogin,
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                backgroundColor: Colors.blue,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              child: Text('Login'.tr, style: const TextStyle(fontSize: 18)),
                            ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const Expanded(child: Divider()),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              child: Text('OR'.tr, style: const TextStyle(color: Colors.grey)),
                            ),
                            const Expanded(child: Divider()),
                          ],
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          onPressed: _isLoading ? null : _handleGoogleSignIn,
                          icon: const Icon(Icons.login, color: Colors.red), // Placeholder icon
                          label: Text('Sign in with Google'.tr),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            side: const BorderSide(color: Colors.grey),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text("Don't have an account?".tr),
                            TextButton(
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (context) => const SignUp()),
                                );
                              },
                              child: Text('Sign Up'.tr),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Score a game right away — no account needed.
                        FilledButton.tonalIcon(
                          onPressed: () {
                            UIHelpers.hapticDoublePulse();
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const QuickPlaySetupPage()),
                            );
                          },
                          icon: const Icon(Icons.bolt_rounded),
                          label: Text('Quick Play — no account needed'.tr),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
