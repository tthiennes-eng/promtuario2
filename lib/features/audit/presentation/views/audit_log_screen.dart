import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/audit/presentation/viewmodels/audit_viewmodel.dart';
import 'package:promt/features/audit/domain/entities/audit_log.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Tela de Logs de Auditoria e Transparência (LGPD).
class AuditLogScreen extends ConsumerStatefulWidget {
  const AuditLogScreen({super.key});

  @override
  ConsumerState<AuditLogScreen> createState() => _AuditLogScreenState();
}

class _AuditLogScreenState extends ConsumerState<AuditLogScreen> {
  bool _loadingMore = false;

  Future<void> _handleLoadMore(AuditViewModel notifier) async {
    if (_loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      await notifier.loadMore();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erro ao carregar mais logs: $e'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _loadingMore = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final logsAsync = ref.watch(auditViewModelProvider);
    final notifier = ref.read(auditViewModelProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Logs de Auditoria (LGPD)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => notifier.refresh(),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: logsAsync.when(
        data: (logs) {
          final totalCount = notifier.totalCount > logs.length ? notifier.totalCount : logs.length;
          final hasMore = notifier.hasMore;
          return Column(
            children: [
              _buildAuditStats(logs, totalCount),
              const Divider(height: 1),
              Expanded(
                child: logs.isEmpty
                    ? const Center(child: Text('Nenhum registro encontrado.'))
                    : ListView.builder(
                        itemCount: logs.length + (hasMore ? 1 : 0),
                        padding: const EdgeInsets.all(16),
                        itemBuilder: (context, index) {
                          if (index >= logs.length) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Center(
                                child: OutlinedButton.icon(
                                  onPressed: _loadingMore ? null : () => _handleLoadMore(notifier),
                                  icon: _loadingMore
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      : const Icon(Icons.expand_more),
                                  label: Text(
                                    _loadingMore
                                        ? 'Carregando...'
                                        : 'Carregar mais (${logs.length} de $totalCount)',
                                  ),
                                ),
                              ),
                            );
                          }
                          final log = logs[index];
                          return _AuditLogTile(log: log);
                        },
                      ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => notifier.refresh(),
        ),
      ),
    );
  }

  Widget _buildAuditStats(List<AuditLog> logs, int totalCount) {
    final agora = DateTime.now();
    final todayCount = logs.where((l) {
      final local = l.dataHora.toLocal();
      return local.day == agora.day &&
          local.month == agora.month &&
          local.year == agora.year;
    }).length;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      color: Colors.blue.withValues(alpha: 0.05),
      child: Wrap(
        spacing: 20,
        runSpacing: 12,
        alignment: WrapAlignment.spaceAround,
        children: [
          _buildStatItem('Total de Registros', totalCount.toString()),
          _buildStatItem('Carregados', logs.length.toString()),
          _buildStatItem('Acessos Hoje (carregados)', todayCount.toString()),
        ],
      ),
    );
  }

  Widget _buildStatItem(String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF006494))),
        Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ],
    );
  }
}

class _AuditLogTile extends StatelessWidget {
  final AuditLog log;
  const _AuditLogTile({required this.log});

  @override
  Widget build(BuildContext context) {
    final ipLabel = (log.ipAddress != null && log.ipAddress!.trim().isNotEmpty)
        ? log.ipAddress!.trim()
        : 'N/A';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: _getActionColor(log.acao).withValues(alpha: 0.1),
          child: Icon(_getActionIcon(log.acao), color: _getActionColor(log.acao), size: 20),
        ),
        title: Text(
          log.acao,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        subtitle: Text(
          '${DateFormat('dd/MM/yyyy HH:mm:ss').format(log.dataHora.toLocal())} • IP: $ipLabel',
          style: const TextStyle(fontSize: 12, color: Colors.grey),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Detalhes do Evento:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  child: Text(
                    log.detalhes.isNotEmpty ? log.detalhes : 'Sem detalhes adicionais.',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  ),
                ),
                const SizedBox(height: 8),
                Text('Usuário ID: ${log.usuarioId}', style: const TextStyle(fontSize: 10, color: Colors.grey)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  IconData _getActionIcon(String action) {
    if (action.contains('LOGIN')) return Icons.login;
    if (action.contains('GET')) return Icons.visibility_outlined;
    if (action.contains('POST')) return Icons.add_circle_outline;
    if (action.contains('PUT') || action.contains('PATCH')) return Icons.edit_note;
    if (action.contains('DELETE')) return Icons.delete_forever_outlined;
    return Icons.info_outline;
  }

  Color _getActionColor(String action) {
    if (action.contains('DELETE')) return Colors.red;
    if (action.contains('POST')) return Colors.green;
    if (action.contains('PUT') || action.contains('PATCH')) return Colors.orange;
    if (action.contains('LOGIN')) return Colors.blue;
    return Colors.blueGrey;
  }
}
