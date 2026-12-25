import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';

/// Armazena o nome da dupla responsável selecionado/informado para o atendimento atual
/// de cada paciente (chave = patientId). Quando nulo/vazio, resolve automaticamente
/// a partir do agendamento ativo/mais recente do paciente ou do usuário aluno autenticado.
final activeResponsiblePairOverrideProvider =
    StateProvider.autoDispose.family<String?, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return null;
});

/// Resolve a dupla responsável vigente para um paciente específico.
final effectiveResponsiblePairProvider =
    Provider.autoDispose.family<String, String>((ref, patientId) {
  final manual = ref.watch(activeResponsiblePairOverrideProvider(patientId));
  if (manual != null && manual.trim().isNotEmpty) {
    return manual.trim();
  }

  final user = ref.watch(authViewModelProvider).user;
  final appointments =
      ref.watch(allAppointmentsProvider).valueOrNull ?? const <Appointment>[];

  final patientAppts = appointments
      .where((a) =>
          a.patientId == patientId &&
          a.studentName != null &&
          a.studentName!.trim().isNotEmpty &&
          a.status != AppointmentStatus.cancelled)
      .toList();

  if (patientAppts.isNotEmpty) {
    final now = DateTime.now();
    // Prioriza consulta em andamento / chegou / mesmo dia; depois a mais próxima/recente
    patientAppts.sort((a, b) {
      int score(Appointment appt) {
        if (appt.status == AppointmentStatus.inProgress) return 0;
        if (appt.status == AppointmentStatus.arrived) return 1;
        final local = appt.startTime.toLocal();
        if (local.year == now.year &&
            local.month == now.month &&
            local.day == now.day) {
          return 2;
        }
        return 3;
      }

      final cmp = score(a).compareTo(score(b));
      if (cmp != 0) return cmp;
      return b.startTime.compareTo(a.startTime);
    });

    final chosen = patientAppts.first.studentName!.trim();
    if (chosen.isNotEmpty) return chosen;
  }

  if (user != null && user.name.trim().isNotEmpty) {
    if (user.role == UserRole.aluno) {
      return user.name.trim();
    }
    return user.name.trim();
  }

  return '';
});
