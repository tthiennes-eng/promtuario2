import '../entities/appointment.dart';
import '../entities/registration_queue_item.dart';

/// Contrato para o Repositório de Agenda.
abstract class IAppointmentRepository {
  /// Recupera agendamentos para um intervalo de datas e opcionalmente uma clínica.
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
    bool throwOnRemoteError = false,
  });

  /// Recupera a fila de pacientes na ordem cronológica de cadastro,
  /// atualizada automaticamente conforme os procedimentos são realizados.
  Future<List<RegistrationQueueItem>> getRegistrationQueue({String? clinicId});

  /// Cria um novo agendamento.
  Future<Appointment> scheduleAppointment(Appointment appointment);

  /// Atualiza o status de um agendamento (ex: Confirmar, Cancelar).
  Future<void> updateAppointmentStatus(String id, AppointmentStatus status);

  Future<void> registerArrival(String id);
  Future<void> registerStart(String id);
  Future<void> registerFinish(String id);

  /// Permite que o aluno logado assuma um atendimento após a chegada do paciente.
  Future<void> claimAppointment(
    String id, {
    String? studentId,
    String? studentName,
    bool startImmediately = false,
  });

  /// Permite que a equipe (Admin/Coordenador/Professor/Recepção) atribua um aluno/dupla ao agendamento.
  Future<void> assignStudent(
    String id, {
    required String studentId,
    String? studentName,
  });

  /// Reagenda uma consulta para novo horário.
  Future<void> rescheduleAppointment(String id, DateTime newStart, DateTime newEnd);

  /// Sincroniza agendamentos feitos em modo offline.
  Future<void> syncAppointments();

  /// Registra e gera mensagem de lembrete/confirmação para um agendamento.
  Future<AppointmentReminderResult> sendReminder(String id);
}

class AppointmentReminderResult {
  final String appointmentId;
  final String patientName;
  final String? patientPhone;
  final String clinicName;
  final String reminderMessage;

  const AppointmentReminderResult({
    required this.appointmentId,
    required this.patientName,
    this.patientPhone,
    required this.clinicName,
    required this.reminderMessage,
  });

  factory AppointmentReminderResult.fromJson(Map<String, dynamic> json) {
    return AppointmentReminderResult(
      appointmentId: (json['appointmentId'] ?? '').toString(),
      patientName: (json['patientName'] ?? 'Paciente').toString(),
      patientPhone: json['patientPhone']?.toString(),
      clinicName: (json['clinicName'] ?? 'Clínica').toString(),
      reminderMessage: (json['reminderMessage'] ?? '').toString(),
    );
  }
}
