import '../entities/wait_list_entry.dart';

/// Contrato para o Repositório de Lista de Espera.
/// Gerencia a fila de pacientes aguardando vagas.
abstract class IWaitListRepository {
  /// Recupera as entradas ativas na lista de espera de uma clínica.
  Future<List<WaitListEntry>> getWaitListByClinic(String clinicId);

  /// Recupera todas as entradas ativas na lista de espera de todas as clínicas.
  Future<List<WaitListEntry>> getAllActiveWaitList();

  /// Adiciona um paciente à lista de espera.
  Future<void> addToWaitList(WaitListEntry entry);

  /// Resolve uma entrada (marcar como agendado).
  Future<void> resolveEntry(String entryId);

  /// Sincroniza entradas criadas offline com o servidor.
  Future<void> syncWaitList();

  /// Retorna pacientes compatíveis da fila de espera ranqueados por compatibilidade, prioridade e tempo de espera.
  Future<List<WaitListSuggestion>> getSuggestions(
    String clinicId, {
    String? procedureName,
    String? excludePatientId,
    int limit = 5,
  });
}
