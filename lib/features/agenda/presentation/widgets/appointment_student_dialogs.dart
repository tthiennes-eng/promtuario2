import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

/// Exibe o diálogo para um Aluno assumir um atendimento que já teve chegada registrada pela recepção.
/// Retorna `true` se o atendimento foi assumido com sucesso.
Future<bool> showClaimAppointmentDialog({
  required BuildContext context,
  required WidgetRef ref,
  required Appointment appointment,
}) async {
  final currentUser = ref.read(authViewModelProvider).user;
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _ClaimAppointmentDialog(
      appointment: appointment,
      currentUser: currentUser,
    ),
  );
  return result == true;
}

class _ClaimAppointmentDialog extends ConsumerStatefulWidget {
  final Appointment appointment;
  final User? currentUser;

  const _ClaimAppointmentDialog({
    required this.appointment,
    required this.currentUser,
  });

  @override
  ConsumerState<_ClaimAppointmentDialog> createState() =>
      _ClaimAppointmentDialogState();
}

class _ClaimAppointmentDialogState
    extends ConsumerState<_ClaimAppointmentDialog> {
  late final TextEditingController _pairController;
  bool _startImmediately = true;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _pairController = TextEditingController(
      text: widget.currentUser?.name ?? '',
    );
  }

  @override
  void dispose() {
    _pairController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_isSubmitting,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.assignment_ind_outlined, color: Color(0xFF006494)),
            SizedBox(width: 10),
            Expanded(child: Text('Assumir Atendimento')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Paciente: ${widget.appointment.patientName}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                'Ao assumir este atendimento, o prontuário do paciente será liberado para você imediatamente e o vínculo ficará registrado na auditoria.',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _pairController,
                enabled: !_isSubmitting,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'Nome do Aluno / Dupla',
                  hintText: 'Ex.: Ana Silva / João Souza',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: _startImmediately,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'Iniciar atendimento agora',
                  style: TextStyle(fontSize: 13.5),
                ),
                onChanged: _isSubmitting
                    ? null
                    : (v) => setState(() => _startImmediately = v ?? true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSubmitting ? null : () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
            onPressed: _isSubmitting
                ? null
                : () async {
                    setState(() => _isSubmitting = true);
                    try {
                      await ref
                          .read(appointmentViewModelProvider.notifier)
                          .claimAppointment(
                            widget.appointment.id,
                            studentId: widget.currentUser?.id,
                            studentName: _pairController.text.trim().isEmpty
                                ? widget.currentUser?.name
                                : _pairController.text.trim(),
                            startImmediately: _startImmediately,
                          );
                      if (context.mounted) Navigator.pop(context, true);
                    } catch (e) {
                      if (mounted) {
                        setState(() => _isSubmitting = false);
                      }
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              e.toString().replaceFirst('Exception: ', ''),
                            ),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  },
            icon: _isSubmitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.check, size: 18),
            label: Text(_isSubmitting ? 'Assumindo...' : 'Confirmar'),
          ),
        ],
      ),
    );
  }
}

/// Exibe o diálogo para Professor, Coordenador, Admin ou Recepção atribuir/trocar
/// o aluno responsável por um agendamento.
/// Retorna `true` se a atribuição foi concluída com sucesso.
Future<bool> showAssignStudentDialog({
  required BuildContext context,
  required WidgetRef ref,
  required Appointment appointment,
}) async {
  List<User> students = const [];
  String? loadError;
  try {
    final fetched = await ref
        .read(userManagementRepositoryProvider)
        .getUsers(role: UserRole.aluno);
    students = fetched.where((u) => u.isActive).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  } catch (e) {
    loadError = 'Não foi possível carregar a lista de alunos.';
  }

  if (!context.mounted) return false;

  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _AssignStudentDialog(
      appointment: appointment,
      students: students,
      loadError: loadError,
    ),
  );
  return result == true;
}

class _AssignStudentDialog extends ConsumerStatefulWidget {
  final Appointment appointment;
  final List<User> students;
  final String? loadError;

  const _AssignStudentDialog({
    required this.appointment,
    required this.students,
    required this.loadError,
  });

  @override
  ConsumerState<_AssignStudentDialog> createState() =>
      _AssignStudentDialogState();
}

class _AssignStudentDialogState extends ConsumerState<_AssignStudentDialog> {
  String? _selectedStudentId;
  late final TextEditingController _pairController;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    final appt = widget.appointment;
    final students = widget.students;
    _selectedStudentId = (appt.studentId != null &&
            students.any((s) => s.id == appt.studentId))
        ? appt.studentId
        : (students.isNotEmpty ? students.first.id : null);

    final initialName = (appt.studentName != null &&
            appt.studentName!.trim().isNotEmpty)
        ? appt.studentName!.trim()
        : (_selectedStudentId != null
            ? (students.where((s) => s.id == _selectedStudentId).firstOrNull?.name ?? '')
            : '');
    _pairController = TextEditingController(text: initialName);
  }

  @override
  void dispose() {
    _pairController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final students = widget.students;
    final loadError = widget.loadError;

    return PopScope(
      canPop: !_isSubmitting,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.school_outlined, color: Color(0xFF006494)),
            SizedBox(width: 10),
            Expanded(child: Text('Atribuir Aluno / Dupla')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Paciente: ${widget.appointment.patientName}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              if (loadError != null)
                Text(loadError, style: TextStyle(color: cs.error))
              else if (students.isEmpty)
                const Text(
                  'Nenhum usuário com perfil Aluno ativo encontrado. Cadastre um aluno na gestão de usuários primeiro.',
                )
              else ...[
                DropdownButtonFormField<String>(
                  key: ValueKey('assign_student_$_selectedStudentId'),
                  initialValue: _selectedStudentId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Aluno Responsável',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: students
                      .map(
                        (s) => DropdownMenuItem<String>(
                          value: s.id,
                          child: Text(s.name, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: _isSubmitting
                      ? null
                      : (val) {
                          if (val == null) return;
                          final picked = students.where((s) => s.id == val).firstOrNull;
                          if (picked == null) return;
                          setState(() {
                            _selectedStudentId = val;
                            _pairController.text = picked.name;
                          });
                        },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pairController,
                  enabled: !_isSubmitting,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: 'Nome da Dupla / Exibição (opcional)',
                    hintText: 'Ex.: Ana Silva / João Souza',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSubmitting ? null : () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          if (students.isNotEmpty)
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
              onPressed: _isSubmitting || _selectedStudentId == null
                  ? null
                  : () async {
                      setState(() => _isSubmitting = true);
                      try {
                        await ref
                            .read(appointmentViewModelProvider.notifier)
                            .assignStudent(
                              widget.appointment.id,
                              studentId: _selectedStudentId!,
                              studentName: _pairController.text.trim(),
                            );
                        if (context.mounted) Navigator.pop(context, true);
                      } catch (e) {
                        if (mounted) {
                          setState(() => _isSubmitting = false);
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                e.toString().replaceFirst('Exception: ', ''),
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    },
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.check, size: 18),
              label: Text(_isSubmitting ? 'Salvando...' : 'Atribuir'),
            ),
        ],
      ),
    );
  }
}
