import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

/// Exibe uma mensagem de erro amigável em português nas fichas clínicas do prontuário,
/// tratando especialmente HTTP 403 (acesso restrito / paciente sem vínculo com o aluno) e 401.
class ClinicalSheetErrorView extends ConsumerWidget {
  final Object error;
  final VoidCallback? onRetry;
  final bool compact;

  const ClinicalSheetErrorView({
    super.key,
    required this.error,
    this.onRetry,
    this.compact = false,
  });

  static ({IconData icon, Color color, String title, String message, bool showAgendaShortcut})
      describeError(Object error, UserRole? role) {
    if (error is OfflineDisabledException) {
      return (
        icon: Icons.wifi_off_rounded,
        color: Colors.orange.shade700,
        title: 'Sem conexão com o servidor da clínica',
        message: error.message,
        showAgendaShortcut: false,
      );
    }
    if (error is DioException) {
      final status = error.response?.statusCode;
      final serverMsg = error.response?.data is Map
          ? (error.response!.data['message'] ?? error.response!.data['Message'])?.toString()
          : (error.response?.data is String && (error.response!.data as String).trim().isNotEmpty
              ? (error.response!.data as String).trim()
              : null);

      if (status == 403) {
        if (role == UserRole.aluno) {
          return (
            icon: Icons.lock_outline_rounded,
            color: Colors.amber.shade700,
            title: 'Acesso restrito a este prontuário',
            message:
                'Para abrir as fichas clínicas deste paciente, é necessário ter um atendimento vinculado a você. Vá até a Agenda e clique em "Assumir Atendimento" quando a recepção registrar a chegada do paciente, ou solicite a atribuição ao professor/recepção.',
            showAgendaShortcut: true,
          );
        }
        if (role == UserRole.recepcionista || role == UserRole.secretaria) {
          return (
            icon: Icons.lock_outline_rounded,
            color: Colors.amber.shade700,
            title: 'Ficha exclusiva da equipe clínica',
            message:
                'Seu perfil administrativo tem acesso apenas ao TCLE e aos Encaminhamentos. As fichas clínicas são restritas à equipe odontológica.',
            showAgendaShortcut: false,
          );
        }
        return (
          icon: Icons.lock_outline_rounded,
          color: Colors.amber.shade700,
          title: 'Acesso não autorizado',
          message: serverMsg ?? 'Você não tem permissão para acessar esta ficha clínica.',
          showAgendaShortcut: false,
        );
      }

      if (status == 401) {
        return (
          icon: Icons.key_off_outlined,
          color: Colors.red.shade600,
          title: 'Sessão expirada',
          message: 'Faça login novamente para continuar acessando o prontuário.',
          showAgendaShortcut: false,
        );
      }

      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return (
          icon: Icons.wifi_off_rounded,
          color: Colors.orange.shade700,
          title: 'Sem conexão com o servidor',
          message: 'Verifique sua rede ou se o backend está ativo e tente novamente.',
          showAgendaShortcut: false,
        );
      }

      if (serverMsg != null && serverMsg.isNotEmpty) {
        return (
          icon: Icons.error_outline_rounded,
          color: Colors.red.shade600,
          title: 'Não foi possível carregar a ficha',
          message: serverMsg,
          showAgendaShortcut: false,
        );
      }
    }

    return (
      icon: Icons.error_outline_rounded,
      color: Colors.red.shade600,
      title: 'Não foi possível carregar a ficha',
      message: error.toString().replaceFirst('Exception: ', ''),
      showAgendaShortcut: false,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final role = ref.watch(authViewModelProvider).user?.role;
    final info = describeError(error, role);
    final cs = Theme.of(context).colorScheme;

    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        child: Row(
          children: [
            Icon(info.icon, color: info.color, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${info.title}: ${info.message}',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: info.color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(info.icon, size: 44, color: info.color),
              ),
              const SizedBox(height: 16),
              Text(
                info.title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                info.message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (info.showAgendaShortcut)
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
                      onPressed: () {
                        final router = GoRouter.maybeOf(context);
                        if (router != null) {
                          router.go('/dashboard/agenda');
                        }
                      },
                      icon: const Icon(Icons.calendar_month_outlined, size: 18),
                      label: const Text('Ir para a Agenda'),
                    ),
                  if (onRetry != null)
                    OutlinedButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Tentar Novamente'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
