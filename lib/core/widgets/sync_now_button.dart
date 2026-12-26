import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/providers/sync_status_provider.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

/// Botão reutilizável para sincronizar dados em tempo real entre computadores conectados ao servidor.
/// Executa envio (push) de pendências + recebimento (pull) de novos pacientes/agendamentos + reconexão SignalR.
class SyncNowButton extends ConsumerWidget {
  final bool compact;

  const SyncNowButton({super.key, this.compact = false});

  Future<void> _handleSync(BuildContext context, WidgetRef ref) async {
    final coordinator = ref.read(syncCoordinatorProvider);
    final outcome = await coordinator.syncWithServerNow();
    if (!context.mounted) return;

    final res = outcome.result;
    final remaining = outcome.remainingPending;

    if (!res.success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.errorMessage ?? 'Não foi possível sincronizar com o servidor.'),
          backgroundColor: res.isOfflineDemo ? Colors.blueGrey : Colors.red.shade700,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final isOfflineEnabled = OfflinePolicy.isOfflineModeEnabled;
    final hasPending = isOfflineEnabled && remaining.total > 0;
    final message = hasPending
        ? 'Dados atualizados (${res.patientsCount} paciente(s)). Ainda há ${remaining.total} pendência(s): ${remaining.breakdown}.'
        : (isOfflineEnabled
            ? 'Sincronizado em tempo real! ${res.patientsCount} paciente(s) e ${res.appointmentsCount} agendamento(s) atualizados.'
            : 'Dados atualizados do servidor! ${res.patientsCount} paciente(s) e ${res.appointmentsCount} agendamento(s) carregados.');

    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: hasPending ? Colors.orange.shade800 : Colors.green.shade700,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: hasPending ? 7 : 3),
        action: hasPending
            ? SnackBarAction(
                label: 'Limpar',
                textColor: Colors.white,
                onPressed: () {
                  if (!context.mounted) return;
                  _confirmDiscardPending(context, coordinator, messenger, remaining);
                },
              )
            : null,
      ),
    );
  }

  Future<void> _confirmDiscardPending(
    BuildContext context,
    SyncCoordinator coordinator,
    ScaffoldMessengerState messenger,
    PendingSyncSummary remaining,
  ) async {
    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Descartar pendências locais?'),
        content: Text(
          'Remover do cache local ${remaining.total} registro(s) pendente(s) (${remaining.breakdown}) que não puderam ser enviados ao servidor? Os dados já salvos no PostgreSQL não serão afetados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Remover pendência(s)'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await coordinator.discardPendingLocalRecords();
      if (messenger.mounted) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Pendência(s) local(is) removida(s) com sucesso.'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authViewModelProvider.select((s) => s.user));
    if (user == null || OfflineDemoSession.isActive || OfflineDemoSession.isDemoUserId(user.id)) {
      return const SizedBox.shrink();
    }

    ref.watch(syncCoordinatorProvider);
    final isSyncing = ref.watch(isSyncingNowProvider);
    final lastSync = ref.watch(lastSyncTimeProvider);
    final pendingSummary =
        ref.watch(pendingSyncSummaryProvider).valueOrNull ?? const PendingSyncSummary();
    final pendingCount = pendingSummary.total;

    final isOfflineEnabled = OfflinePolicy.isOfflineModeEnabled;
    final lastSyncLabel = lastSync != null
        ? 'Última atualização: ${DateFormat('HH:mm:ss').format(lastSync)}'
        : (isOfflineEnabled
            ? 'Clique para sincronizar pacientes e agenda entre computadores'
            : 'Modo somente online (celular) — clique para atualizar dados do servidor da clínica');
    final tooltipText = (isOfflineEnabled && pendingCount > 0)
        ? 'Pendente de envio: ${pendingSummary.breakdown}. $lastSyncLabel'
        : lastSyncLabel;

    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warningAccent =
        isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

    final accentColor = (isOfflineEnabled && pendingCount > 0) ? warningAccent : cs.primary;
    final bgColor = accentColor.withValues(alpha: isDark ? 0.14 : 0.10);
    final borderColor = accentColor.withValues(alpha: isDark ? 0.42 : 0.35);

    final labelText = isSyncing
        ? (isOfflineEnabled ? 'Sincronizando...' : 'Atualizando...')
        : (isOfflineEnabled
            ? (pendingCount > 0 ? 'Sincronizar ($pendingCount)' : 'Sincronizar')
            : 'Atualizar');

    if (compact) {
      return Tooltip(
        message: tooltipText,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: OutlinedButton.icon(
            onPressed: isSyncing ? null : () => _handleSync(context, ref),
            icon: isSyncing
                ? SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: accentColor),
                  )
                : Icon(Icons.sync, size: 17, color: accentColor),
            label: Text(
              labelText,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: accentColor,
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: bgColor,
              side: BorderSide(color: borderColor),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: tooltipText,
      child: ActionChip(
        avatar: isSyncing
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: accentColor),
              )
            : Icon(Icons.sync, size: 16, color: accentColor),
        label: Text(
          labelText,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: accentColor,
          ),
        ),
        backgroundColor: bgColor,
        side: BorderSide(color: borderColor),
        onPressed: isSyncing ? null : () => _handleSync(context, ref),
      ),
    );
  }
}
