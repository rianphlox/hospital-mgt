import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../utils/responsive.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  String? _selectedEmail;
  bool _isPasswordVisible = false;

  Color _getRoleColor(String role) {
    switch (role.toLowerCase()) {
      case 'admin':
        return const Color(0xFFEF4444);
      case 'cashier':
        return const Color(0xFFF59E0B);
      case 'nurse':
        return const Color(0xFF06B6D4);
      default:
        return const Color(0xFF94A3B8);
    }
  }

  IconData _getRoleIcon(String role) {
    switch (role.toLowerCase()) {
      case 'admin':
        return Icons.admin_panel_settings_rounded;
      case 'cashier':
        return Icons.payment_rounded;
      case 'nurse':
        return Icons.medical_services_rounded;
      default:
        return Icons.person_rounded;
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.3),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final small = Responsive.isSmall(context);
    final logoSize = Responsive.scale(context, small ? 72 : 88);
    final titleSize = Responsive.font(context, small ? 32 : 38);
    final pad = Responsive.scale(context, 16);

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF0F766E),
              Color(0xFF059669),
              Color(0xFF10B981),
            ],
            stops: [0.0, 0.6, 1.0],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: pad, vertical: pad * 0.75),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.sizeOf(context).height -
                    MediaQuery.paddingOf(context).vertical -
                    pad * 1.5,
              ),
              child: IntrinsicHeight(
                child: FadeTransition(
                  opacity: _fadeAnimation,
                  child: SlideTransition(
                    position: _slideAnimation,
                    child: Column(
                      children: [
                        const Spacer(),
                        // Logo
                        Container(
                          width: logoSize,
                          height: logoSize,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(logoSize * 0.28),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.1),
                                blurRadius: 16,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Container(
                                width: logoSize * 0.4,
                                height: logoSize * 0.4,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF10B981),
                                  borderRadius: BorderRadius.circular(logoSize * 0.12),
                                ),
                              ),
                              Icon(
                                Icons.add,
                                color: Colors.white,
                                size: logoSize * 0.28,
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: Responsive.scale(context, 16)),
                        Text(
                          'CrownLog',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: titleSize,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                            height: 1.1,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Hospital Management System',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: Responsive.font(context, 14),
                            fontWeight: FontWeight.w500,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        SizedBox(height: Responsive.scale(context, small ? 20 : 32)),
                        // Form
                        Consumer<AuthProvider>(
                          builder: (context, authProvider, _) {
                            return Form(
                              key: _formKey,
                              child: Column(
                                children: [
                                  // Quick Login
                                  Container(
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.12),
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                                          child: Text(
                                            'Quick Login',
                                            style: TextStyle(
                                              color: Colors.white.withValues(alpha: 0.9),
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        ...authProvider.getTestUserEmails().map((email) {
                                          final userData = authProvider.getTestUserData(email);
                                          final role = userData?['role'] ?? '';
                                          final name = userData?['name'] ?? '';
                                          final selected = _selectedEmail == email;
                                          return Container(
                                            margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                                            child: Material(
                                              color: Colors.transparent,
                                              child: InkWell(
                                                onTap: () {
                                                  setState(() {
                                                    _selectedEmail = email;
                                                    _emailController.text = email;
                                                    _passwordController.text = userData?['password'] ?? '';
                                                  });
                                                },
                                                borderRadius: BorderRadius.circular(12),
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                                  decoration: BoxDecoration(
                                                    color: selected
                                                        ? Colors.white.withValues(alpha: 0.15)
                                                        : Colors.transparent,
                                                    borderRadius: BorderRadius.circular(12),
                                                    border: selected
                                                        ? Border.all(color: Colors.white.withValues(alpha: 0.3))
                                                        : null,
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      Container(
                                                        width: 32,
                                                        height: 32,
                                                        decoration: BoxDecoration(
                                                          color: _getRoleColor(role).withValues(alpha: 0.2),
                                                          borderRadius: BorderRadius.circular(8),
                                                        ),
                                                        child: Icon(
                                                          _getRoleIcon(role),
                                                          color: _getRoleColor(role),
                                                          size: 16,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 10),
                                                      Expanded(
                                                        child: Column(
                                                          crossAxisAlignment: CrossAxisAlignment.start,
                                                          children: [
                                                            Text(
                                                              name,
                                                              style: const TextStyle(
                                                                color: Colors.white,
                                                                fontSize: 13,
                                                                fontWeight: FontWeight.w600,
                                                              ),
                                                            ),
                                                            Text(
                                                              role.toUpperCase(),
                                                              style: TextStyle(
                                                                color: _getRoleColor(role),
                                                                fontSize: 10,
                                                                fontWeight: FontWeight.w500,
                                                                letterSpacing: 0.4,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                      if (selected)
                                                        Icon(
                                                          Icons.check_circle,
                                                          color: Colors.white.withValues(alpha: 0.8),
                                                          size: 16,
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          );
                                        }),
                                        const SizedBox(height: 6),
                                      ],
                                    ),
                                  ),
                                  SizedBox(height: Responsive.scale(context, 16)),
                                  // Email
                                  TextFormField(
                                    controller: _emailController,
                                    style: const TextStyle(color: Colors.white, fontSize: 14),
                                    decoration: InputDecoration(
                                      labelText: 'Email',
                                      isDense: true,
                                      filled: true,
                                      fillColor: Colors.white.withValues(alpha: 0.08),
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                      ),
                                      focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: const BorderSide(color: Colors.white, width: 2),
                                      ),
                                      labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14),
                                      prefixIcon: Icon(Icons.email_outlined, color: Colors.white.withValues(alpha: 0.7), size: 20),
                                    ),
                                    validator: (value) {
                                      if (value?.isEmpty ?? true) return 'Please enter email';
                                      if (!value!.contains('@')) return 'Please enter a valid email';
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  // Password
                                  TextFormField(
                                    controller: _passwordController,
                                    obscureText: !_isPasswordVisible,
                                    style: const TextStyle(color: Colors.white, fontSize: 14),
                                    decoration: InputDecoration(
                                      labelText: 'Password',
                                      isDense: true,
                                      filled: true,
                                      fillColor: Colors.white.withValues(alpha: 0.08),
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                      ),
                                      focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: const BorderSide(color: Colors.white, width: 2),
                                      ),
                                      labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14),
                                      prefixIcon: Icon(Icons.lock_outline, color: Colors.white.withValues(alpha: 0.7), size: 20),
                                      suffixIcon: IconButton(
                                        icon: Icon(
                                          _isPasswordVisible ? Icons.visibility_off : Icons.visibility,
                                          color: Colors.white.withValues(alpha: 0.7),
                                          size: 20,
                                        ),
                                        onPressed: () => setState(() => _isPasswordVisible = !_isPasswordVisible),
                                      ),
                                    ),
                                    validator: (value) {
                                      if (value?.isEmpty ?? true) return 'Please enter password';
                                      return null;
                                    },
                                  ),
                                  SizedBox(height: Responsive.scale(context, 16)),
                                  // Button
                                  SizedBox(
                                    width: double.infinity,
                                    height: Responsive.scale(context, 50),
                                    child: ElevatedButton(
                                      onPressed: authProvider.isLoading
                                          ? null
                                          : () async {
                                              if (_formKey.currentState!.validate()) {
                                                final success = await authProvider.signInWithEmailPassword(
                                                  _emailController.text,
                                                  _passwordController.text,
                                                );
                                                if (!success && context.mounted) {
                                                  ScaffoldMessenger.of(context).showSnackBar(
                                                    const SnackBar(
                                                      content: Text('Sign in failed. Please check your credentials.'),
                                                      backgroundColor: Colors.red,
                                                    ),
                                                  );
                                                }
                                              }
                                            },
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.white,
                                        foregroundColor: const Color(0xFF059669),
                                        elevation: 8,
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                      ),
                                      child: authProvider.isLoading
                                          ? const SizedBox(
                                              height: 20,
                                              width: 20,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : const Text(
                                              'Sign In',
                                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        SizedBox(height: Responsive.scale(context, 16)),
                        Text(
                          '💡 Tip: Tap any user card above for quick login',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.8),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const Spacer(flex: 2),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
