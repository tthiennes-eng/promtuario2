import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../viewmodels/auth_viewmodel.dart';
import '../../domain/entities/user.dart';
import '../../../../core/security/offline_policy.dart';
import '../../../../core/security/storage_service.dart';
import '../../../../core/widgets/server_ip_dialog.dart';

/// Tela de Login profissional com Material 3.
/// Implementa validações rigorosas e integração completa com o backend.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _rememberMe = true; // Opção de lembrar o e-mail na tela de login

  @override
  void initState() {
    super.initState();
    _loadSavedLoginPreferences();
  }

  Future<void> _loadSavedLoginPreferences() async {
    try {
      final storage = ref.read(storageServiceProvider);
      if (ref.read(authViewModelProvider).user == null) {
        await storage.clearSession();
      }
      final remember = await storage.getRememberMe();
      final savedEmail = await storage.getSavedEmail();
      await storage.getSavedPassword(); // Remove eventual senha legada em disco
      if (!mounted) return;
      setState(() {
        _rememberMe = remember;
        if (remember && savedEmail != null && savedEmail.isNotEmpty) {
          _emailController.text = savedEmail;
        }
      });
    } catch (e) {
      debugPrint('Erro ao carregar credenciais salvas: $e');
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (_formKey.currentState!.validate()) {
      await ref.read(authViewModelProvider.notifier).login(
            _emailController.text.trim(),
            _passwordController.text,
            rememberMe: _rememberMe,
          );

      if (!mounted) return;

      final state = ref.read(authViewModelProvider);
      if (state.errorMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(state.errorMessage!),
            backgroundColor: Theme.of(context).colorScheme.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authViewModelProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      floatingActionButton: FloatingActionButton.small(
        onPressed: () => showServerIpDialog(context, ref),
        tooltip: 'Configurar Servidor',
        child: const Icon(Icons.dns_outlined),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          final isLandscape = width >= height;

          // Dimensões reais dos assets recortados com a palavra ODONTOLOGIA centralizada em x=50%:
          // Wide (1600x911):     faixa vermelha com ODONTOLOGIA termina em 27,1% da altura.
          // Portrait (900x1483): faixa vermelha com ODONTOLOGIA termina em 27,5% da altura.
          final imgW = isLandscape ? 1600.0 : 900.0;
          final imgH = isLandscape ? 911.0 : 1483.0;
          final fasciaBottomRatio = isLandscape ? 0.271 : 0.275;

          final coverScale = math.max(width / imgW, height / imgH);
          final renderedImgH = imgH * coverScale;
          final signBottomY = renderedImgH * fasciaBottomRatio;
          final safeTop = MediaQuery.of(context).padding.top;
          final cardTopOffset = math.max(12.0, signBottomY - safeTop + 14.0);

          return Stack(
            fit: StackFit.expand,
            children: [
              // 1. Imagem ao fundo ancorada no topo central para manter "ODONTOLOGIA" visível acima do login
              Image.asset(
                isLandscape
                    ? 'assets/images/login_background_wide.jpg'
                    : 'assets/images/login_background.png',
                fit: BoxFit.cover,
                alignment: Alignment.topCenter,
                filterQuality: FilterQuality.high,
                errorBuilder: (_, __, ___) => Container(
                  color: cs.surface,
                ),
              ),

              // 2. Gradiente leve no topo (para preservar o letreiro) e mais suave/escuro na base
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.30, 1.0],
                    colors: [
                      Colors.black.withValues(alpha: isDark ? 0.16 : 0.04),
                      Colors.black.withValues(alpha: isDark ? 0.34 : 0.16),
                      Colors.black.withValues(alpha: isDark ? 0.62 : 0.42),
                    ],
                  ),
                ),
              ),

              // 3. Card de login posicionado logo abaixo do letreiro "ODONTOLOGIA" da fachada
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(24, cardTopOffset, 24, 24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 28,
                              vertical: 22,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surface.withValues(alpha: isDark ? 0.92 : 0.92),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: cs.outlineVariant.withValues(alpha: 0.9),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.28),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Form(
                              key: _formKey,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Center(
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        color: cs.primary.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Icon(
                                        Icons.medical_services_outlined,
                                        size: 26,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'SIGOdonto',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(
                                          color: cs.primary,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.4,
                                        ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Sistema Integrado de Gestão Odontológica — UFMA',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: cs.onSurfaceVariant,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Bem-vindo de volta',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          color: cs.onSurface,
                                        ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Acesse sua conta para gerenciar atendimentos e prontuários.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: cs.onSurfaceVariant,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  if (authState.errorMessage != null &&
                                      authState.errorMessage!.trim().isNotEmpty) ...[
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: cs.errorContainer.withValues(alpha: 0.9),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: cs.error.withValues(alpha: 0.45),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.error_outline_rounded,
                                            size: 18,
                                            color: cs.onErrorContainer,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              authState.errorMessage!,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: cs.onErrorContainer,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                  ],
                                  TextFormField(
                                    controller: _emailController,
                                    keyboardType: TextInputType.emailAddress,
                                    enabled: !authState.isLoading,
                                    decoration: const InputDecoration(
                                      labelText: 'E-mail Institucional',
                                      prefixIcon: Icon(Icons.email_outlined),
                                      isDense: true,
                                    ),
                                    validator: (v) =>
                                        (v == null || !v.contains('@'))
                                            ? 'E-mail institucional inválido'
                                            : null,
                                  ),
                                  const SizedBox(height: 12),
                                  TextFormField(
                                    controller: _passwordController,
                                    obscureText: _obscurePassword,
                                    enabled: !authState.isLoading,
                                    textInputAction: TextInputAction.done,
                                    onFieldSubmitted: (_) {
                                      if (!authState.isLoading) _handleLogin();
                                    },
                                    decoration: InputDecoration(
                                      labelText: 'Senha',
                                      prefixIcon: const Icon(Icons.lock_outline),
                                      isDense: true,
                                      suffixIcon: IconButton(
                                        icon: Icon(
                                          _obscurePassword
                                              ? Icons.visibility
                                              : Icons.visibility_off,
                                        ),
                                        onPressed: () => setState(
                                          () => _obscurePassword =
                                              !_obscurePassword,
                                        ),
                                      ),
                                    ),
                                    validator: (v) => (v == null || v.length < 6)
                                        ? 'Senha obrigatória (mín. 6 caracteres)'
                                        : null,
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      InkWell(
                                        borderRadius: BorderRadius.circular(4),
                                        onTap: authState.isLoading
                                            ? null
                                            : () => setState(
                                                  () => _rememberMe =
                                                      !_rememberMe,
                                                ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            SizedBox(
                                              height: 24,
                                              width: 24,
                                              child: Checkbox(
                                                value: _rememberMe,
                                                onChanged: authState.isLoading
                                                    ? null
                                                    : (val) => setState(
                                                          () => _rememberMe =
                                                              val ?? true,
                                                        ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              'Lembrar e-mail',
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                color: cs.onSurface,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: authState.isLoading
                                            ? null
                                            : _showForgotPasswordDialog,
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        child: const Text('Esqueceu a senha?'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 14),
                                  FilledButton(
                                    onPressed: authState.isLoading
                                        ? null
                                        : _handleLogin,
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    child: authState.isLoading
                                        ? SizedBox(
                                            height: 20,
                                            width: 20,
                                            child: CircularProgressIndicator(
                                              color: cs.onPrimary,
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Text(
                                            'Entrar no Sistema',
                                            style: TextStyle(
                                              fontSize: 15.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                  ),
                                  if (OfflinePolicy.isOfflineModeEnabled &&
                                      (kDebugMode ||
                                          const bool.fromEnvironment(
                                            'ENABLE_OFFLINE_DEMO',
                                            defaultValue: false,
                                          ))) ...[
                                    const SizedBox(height: 10),
                                    OutlinedButton.icon(
                                      onPressed: authState.isLoading
                                          ? null
                                          : () async {
                                              await ref
                                                  .read(authViewModelProvider.notifier)
                                                  .loginOfflineDemo();
                                              if (!context.mounted) return;
                                              final state = ref.read(authViewModelProvider);
                                              if (state.errorMessage != null) {
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  SnackBar(
                                                    content: Text(state.errorMessage!),
                                                    backgroundColor:
                                                        Theme.of(context).colorScheme.error,
                                                    behavior: SnackBarBehavior.floating,
                                                  ),
                                                );
                                              }
                                            },
                                      icon: const Icon(Icons.science_outlined, size: 18),
                                      label: const Text(
                                        'Entrar em Modo Demo (Offline)',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(vertical: 12),
                                        foregroundColor: cs.primary,
                                        side: BorderSide(color: cs.primary.withValues(alpha: 0.7)),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    OutlinedButton.icon(
                                      onPressed: authState.isLoading
                                          ? null
                                          : () async {
                                              await ref
                                                  .read(authViewModelProvider.notifier)
                                                  .loginOfflineDemo(role: UserRole.aluno);
                                              if (!context.mounted) return;
                                              final state = ref.read(authViewModelProvider);
                                              if (state.errorMessage != null) {
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  SnackBar(
                                                    content: Text(state.errorMessage!),
                                                    backgroundColor:
                                                        Theme.of(context).colorScheme.error,
                                                    behavior: SnackBarBehavior.floating,
                                                  ),
                                                );
                                              }
                                            },
                                      icon: const Icon(Icons.school_outlined, size: 18),
                                      label: const Text(
                                        'Entrar como Aluno (Demo Offline)',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(vertical: 12),
                                        foregroundColor: cs.secondary,
                                        side: BorderSide(color: cs.secondary.withValues(alpha: 0.7)),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Abre o sistema sem servidor para avaliação (Admin ou Aluno com acesso restrito às fichas clínicas).',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 12),
                                  const Divider(height: 1),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Acesso restrito a alunos, professores e funcionários autorizados pela universidade.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showForgotPasswordDialog() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await showDialog<void>(
      context: context,
      builder: (_) => _ForgotPasswordDialog(
        initialEmail: _emailController.text.trim(),
        messenger: messenger,
        onRequestReset: (email) =>
            ref.read(authViewModelProvider.notifier).requestPasswordReset(email),
      ),
    );
  }
}

class _ForgotPasswordDialog extends StatefulWidget {
  final String initialEmail;
  final ScaffoldMessengerState? messenger;
  final Future<String> Function(String email) onRequestReset;

  const _ForgotPasswordDialog({
    required this.initialEmail,
    required this.messenger,
    required this.onRequestReset,
  });

  @override
  State<_ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<_ForgotPasswordDialog> {
  late final TextEditingController _emailCtrl;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _emailCtrl = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Recuperar Senha'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Informe seu e-mail institucional para registrar a solicitação de redefinição junto ao administrador.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _emailCtrl,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'E-mail institucional',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.email_outlined),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _sending
              ? null
              : () async {
                  final email = _emailCtrl.text.trim();
                  if (email.isEmpty || !email.contains('@')) {
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Informe um e-mail válido.'),
                        backgroundColor: Colors.red,
                      ),
                    );
                    return;
                  }
                  setState(() => _sending = true);
                  try {
                    final msg = await widget.onRequestReset(email);
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      SnackBar(content: Text(msg), backgroundColor: Colors.green),
                    );
                  } catch (e) {
                    if (mounted) {
                      setState(() => _sending = false);
                    }
                    widget.messenger?.showSnackBar(
                      SnackBar(
                        content: Text('Não foi possível enviar solicitação: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                },
          child: _sending
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Solicitar'),
        ),
      ],
    );
  }
}
