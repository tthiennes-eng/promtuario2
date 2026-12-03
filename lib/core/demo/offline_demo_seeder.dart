import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:uuid/uuid.dart';

/// ID fixo (UUID v4 válido) do usuário administrador no Modo Demo Offline.
const String kDemoOfflineUserId = 'd0000000-0000-4000-8000-000000000000';

/// Prefixo exclusivo de todos os IDs gerados para o Modo Demo Offline.
/// Permite limpar integralmente os dados fictícios ao sair do modo demo ou fazer login real.
const String kDemoOfflineIdPrefix = 'd0000000-0000-4000-8000-';

/// Controlador global leve que indica se o aplicativo está em Modo Demo Offline.
/// Quando ativo, o `ApiClient` rejeita chamadas HTTP imediatamente (sem timeout nem 401)
/// e os repositórios operam diretamente sobre o banco SQLite local.
class OfflineDemoSession {
  static bool isActive = false;
  static const _uuid = Uuid();

  static bool isDemoId(String? id) =>
      id != null && id.startsWith(kDemoOfflineIdPrefix);

  /// Gera um UUID v4 válido com o prefixo de demo para limpeza automática ao sair.
  static String newDemoUuid() {
    final tail = _uuid.v4().split('-').last;
    return '$kDemoOfflineIdPrefix$tail';
  }

  static User createDemoUser() => const User(
        id: kDemoOfflineUserId,
        name: 'Usuário Demo (Offline)',
        email: 'demo.offline@sigodonto.ufma.br',
        role: UserRole.admin,
        isActive: true,
      );
}

/// Popula o banco SQLite local com pacientes fictícios, agendamentos, fichas clínicas,
/// odontogramas, periograma, evoluções, lista de espera e equipe acadêmica para avaliação
/// completa do sistema SIGOdonto sem necessidade de servidor ou login.
class OfflineDemoSeeder {
  static const _p1 = '${kDemoOfflineIdPrefix}000000000001';
  static const _p2 = '${kDemoOfflineIdPrefix}000000000002';
  static const _p3 = '${kDemoOfflineIdPrefix}000000000003';
  static const _p4 = '${kDemoOfflineIdPrefix}000000000004';
  static const _p5 = '${kDemoOfflineIdPrefix}000000000005';
  static const _p6 = '${kDemoOfflineIdPrefix}000000000006';

  static const _uAluno1 = '${kDemoOfflineIdPrefix}000000000101';
  static const _uAluno2 = '${kDemoOfflineIdPrefix}000000000102';
  static const _uProf1 = '${kDemoOfflineIdPrefix}000000000103';
  static const _uProf2 = '${kDemoOfflineIdPrefix}000000000104';
  static const _uCoord = '${kDemoOfflineIdPrefix}000000000105';

  /// Insere (idempotente) todo o conjunto de dados fictícios no banco local.
  static Future<void> seed(AppDatabase db) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    // 1. Garante que as 11 clínicas oficiais existam no cache local
    final existingClinics = await db.select(db.clinicsLocal).get();
    final defaultClinics = Clinic.defaultClinics();
    if (existingClinics.isEmpty) {
      for (final c in defaultClinics) {
        await db.into(db.clinicsLocal).insertOnConflictUpdate(
              ClinicsLocalCompanion.insert(
                id: c.id,
                name: c.name,
                description: Value(c.description),
                location: Value(c.location),
                capacity: Value(c.capacity),
                isActive: Value(c.isActive),
                startHour: Value(c.startHour),
                endHour: Value(c.endHour),
                slotDurationMinutes: Value(c.slotDurationMinutes),
              ),
            );
      }
    }

    final activeClinics = existingClinics.isNotEmpty
        ? existingClinics.map((e) => (id: e.id, name: e.name)).toList()
        : defaultClinics.map((e) => (id: e.id, name: e.name)).toList();

    String clinicIdFor(String name) {
      for (final c in activeClinics) {
        if (c.name.toLowerCase() == name.toLowerCase()) return c.id;
      }
      return Clinic.deterministicId(name);
    }

    final cClinica1 = clinicIdFor('Clinica I');
    final cClinica2 = clinicIdFor('Clinica II');
    final cPed = clinicIdFor('Clinica de Odontopediatria');
    final cDtm = clinicIdFor('Clinica de DTM');
    final cAdulto1 = clinicIdFor('Clinica Integrada Adulto I');
    final cAdulto2 = clinicIdFor('Clinica Integrada Adulto II');

    // 2. Usuários fictícios (para seleção de Dupla/Aluno, Professor Supervisor e Gestão de Usuários)
    final demoUsers = [
      (_uAluno1, 'Mariana Costa (Aluna)', 'mariana.costa@discente.ufma.br', 'aluno'),
      (_uAluno2, 'Gabriel Nogueira (Aluno)', 'gabriel.nogueira@discente.ufma.br', 'aluno'),
      (_uProf1, 'Prof. Dr. Carlos Eduardo Matos', 'carlos.matos@ufma.br', 'professor'),
      (_uProf2, 'Profa. Dra. Fernanda Lemos', 'fernanda.lemos@ufma.br', 'professor'),
      (_uCoord, 'Profa. Dra. Patrícia Vasconcelos', 'patricia.vasconcelos@ufma.br', 'coordenador'),
    ];
    for (final u in demoUsers) {
      await db.into(db.usersLocal).insertOnConflictUpdate(
            UsersLocalCompanion.insert(
              id: u.$1,
              name: u.$2,
              email: u.$3,
              role: u.$4,
              isActive: const Value(true),
            ),
          );
    }

    // 3. 6 Pacientes fictícios com perfis demográficos e clínicos variados
    final demoPatients = [
      PatientsLocalCompanion.insert(
        id: _p1,
        fullName: 'Maria Clara Oliveira Santos',
        cpf: '12345678901',
        susNumber: const Value('898001234567890'),
        birthDate: DateTime(now.year - 34, 5, 14),
        email: const Value('maria.clara.demo@email.com'),
        phone: const Value('(98) 98123-4567'),
        gender: const Value('Feminino'),
        createdAt: today.subtract(const Duration(days: 28)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Av. dos Holandeses'),
        number: const Value('420'),
        neighborhood: const Value('Calhau'),
        city: const Value('São Luís'),
        state: const Value('MA'),
        zipCode: const Value('65071-380'),
      ),
      PatientsLocalCompanion.insert(
        id: _p2,
        fullName: 'Lucas Gabriel Mendes Ferreira',
        cpf: '23456789012',
        susNumber: const Value('898002345678901'),
        birthDate: DateTime(now.year - 9, 8, 22),
        email: const Value('resp.lucas.demo@email.com'),
        phone: const Value('(98) 98234-5678'),
        gender: const Value('Masculino'),
        createdAt: today.subtract(const Duration(days: 21)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Rua das Palmeiras'),
        number: const Value('115'),
        neighborhood: const Value('Cohab Anil I'),
        city: const Value('São Luís'),
        state: const Value('MA'),
        zipCode: const Value('65050-450'),
      ),
      PatientsLocalCompanion.insert(
        id: _p3,
        fullName: 'Ana Beatriz Costa Ribeiro',
        cpf: '34567890123',
        susNumber: const Value('898003456789012'),
        birthDate: DateTime(now.year - 38, 2, 9),
        email: const Value('ana.beatriz.demo@email.com'),
        phone: const Value('(98) 98345-6789'),
        gender: const Value('Feminino'),
        createdAt: today.subtract(const Duration(days: 18)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Rua Projetada 12'),
        number: const Value('88'),
        neighborhood: const Value('Maiobão'),
        city: const Value('Paço do Lumiar'),
        state: const Value('MA'),
        zipCode: const Value('65130-000'),
      ),
      PatientsLocalCompanion.insert(
        id: _p4,
        fullName: 'José Raimundo Almeida Silva',
        cpf: '45678901234',
        susNumber: const Value('898004567890123'),
        birthDate: DateTime(now.year - 59, 11, 3),
        email: const Value('jose.raimundo.demo@email.com'),
        phone: const Value('(98) 98456-7890'),
        gender: const Value('Masculino'),
        createdAt: today.subtract(const Duration(days: 15)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Av. Gonçalves Dias'),
        number: const Value('305'),
        neighborhood: const Value('Araçagy'),
        city: const Value('São José de Ribamar'),
        state: const Value('MA'),
        zipCode: const Value('65110-000'),
      ),
      PatientsLocalCompanion.insert(
        id: _p5,
        fullName: 'Pedro Henrique Sousa Lima',
        cpf: '56789012345',
        susNumber: const Value('898005678901234'),
        birthDate: DateTime(now.year - 15, 4, 19),
        email: const Value('pedro.henrique.demo@email.com'),
        phone: const Value('(98) 98567-8901'),
        gender: const Value('Masculino'),
        createdAt: today.subtract(const Duration(days: 10)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Rua Grande'),
        number: const Value('712'),
        neighborhood: const Value('Centro'),
        city: const Value('São Luís'),
        state: const Value('MA'),
        zipCode: const Value('65020-250'),
      ),
      PatientsLocalCompanion.insert(
        id: _p6,
        fullName: 'Francisca das Chagas Nogueira',
        cpf: '67890123456',
        susNumber: const Value('898006789012345'),
        birthDate: DateTime(now.year - 68, 9, 27),
        email: const Value('francisca.nogueira.demo@email.com'),
        phone: const Value('(98) 98678-9012'),
        gender: const Value('Feminino'),
        createdAt: today.subtract(const Duration(days: 6)),
        lgpdConsent: const Value(true),
        isSynced: const Value(true),
        street: const Value('Rua Ceará'),
        number: const Value('540'),
        neighborhood: const Value('Nova Imperatriz'),
        city: const Value('Imperatriz'),
        state: const Value('MA'),
        zipCode: const Value('65907-090'),
      ),
    ];

    for (final p in demoPatients) {
      await db.into(db.patientsLocal).insertOnConflictUpdate(p);
    }

    // 4. Agendamentos distribuídos hoje, nos dias anteriores e nos próximos dias
    final demoAppointments = [
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000201',
        patientId: const Value(_p1),
        patientName: 'Maria Clara Oliveira Santos',
        doctorId: const Value(_uProf1),
        doctorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        startTime: DateTime(today.year, today.month, today.day, 8, 0),
        endTime: DateTime(today.year, today.month, today.day, 9, 0),
        status: 'completed',
        procedureName: const Value('Tratamento Endodôntico — Dente 36'),
        notes: const Value('Odontometria e instrumentação concluídas com sucesso.'),
        clinicId: Value(cClinica2),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000202',
        patientId: const Value(_p2),
        patientName: 'Lucas Gabriel Mendes Ferreira',
        doctorId: const Value(_uProf2),
        doctorName: const Value('Profa. Dra. Fernanda Lemos'),
        studentId: const Value(_uAluno2),
        studentName: const Value('Gabriel Nogueira (Aluno)'),
        professorId: const Value(_uProf2),
        professorName: const Value('Profa. Dra. Fernanda Lemos'),
        startTime: DateTime(today.year, today.month, today.day, 9, 0),
        endTime: DateTime(today.year, today.month, today.day, 10, 0),
        status: 'inProgress',
        procedureName: const Value('Avaliação Odontopediátrica e Profilaxia'),
        notes: const Value('Paciente acompanhado pela mãe; atenção à alergia a Dipirona.'),
        clinicId: Value(cPed),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000203',
        patientId: const Value(_p3),
        patientName: 'Ana Beatriz Costa Ribeiro',
        doctorId: const Value(_uProf2),
        doctorName: const Value('Profa. Dra. Fernanda Lemos'),
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf2),
        professorName: const Value('Profa. Dra. Fernanda Lemos'),
        startTime: DateTime(today.year, today.month, today.day, 10, 30),
        endTime: DateTime(today.year, today.month, today.day, 11, 30),
        status: 'confirmed',
        procedureName: const Value('Ajuste de Placa Miorrelaxante (DTM)'),
        notes: const Value('Reavaliação de sensibilidade em ATM direita.'),
        clinicId: Value(cDtm),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000204',
        patientId: const Value(_p4),
        patientName: 'José Raimundo Almeida Silva',
        doctorId: const Value(_uProf1),
        doctorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        studentId: const Value(_uAluno2),
        studentName: const Value('Gabriel Nogueira (Aluno)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        startTime: DateTime(today.year, today.month, today.day, 14, 0),
        endTime: DateTime(today.year, today.month, today.day, 15, 0),
        status: 'scheduled',
        procedureName: const Value('Raspagem Periodontal + Moldagem PPR'),
        notes: const Value('Verificar glicemia capilar antes do procedimento.'),
        clinicId: Value(cAdulto1),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000205',
        patientId: const Value(_p5),
        patientName: 'Pedro Henrique Sousa Lima',
        doctorId: const Value(_uProf1),
        doctorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        startTime: today.add(const Duration(days: 1, hours: 9)),
        endTime: today.add(const Duration(days: 1, hours: 10)),
        status: 'scheduled',
        procedureName: const Value('Restauração em Resina Composta — Dente 16'),
        notes: const Value('Retorno para finalização de dentística.'),
        clinicId: Value(cClinica1),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000206',
        patientId: const Value(_p6),
        patientName: 'Francisca das Chagas Nogueira',
        doctorId: const Value(_uProf2),
        doctorName: const Value('Profa. Dra. Fernanda Lemos'),
        studentId: const Value(_uAluno2),
        studentName: const Value('Gabriel Nogueira (Aluno)'),
        professorId: const Value(_uProf2),
        professorName: const Value('Profa. Dra. Fernanda Lemos'),
        startTime: today.add(const Duration(days: 2, hours: 15)),
        endTime: today.add(const Duration(days: 2, hours: 16)),
        status: 'scheduled',
        procedureName: const Value('Avaliação de Prótese Removível'),
        notes: const Value('Paciente hipertensa controlada; aferir PA na chegada.'),
        clinicId: Value(cAdulto2),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000207',
        patientId: const Value(_p1),
        patientName: 'Maria Clara Oliveira Santos',
        doctorId: const Value(_uProf1),
        doctorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        startTime: today.subtract(const Duration(days: 3)).add(const Duration(hours: 10)),
        endTime: today.subtract(const Duration(days: 3)).add(const Duration(hours: 11)),
        status: 'completed',
        procedureName: const Value('Abertura Coronária e Acesso — Dente 36'),
        notes: const Value('Sessão inicial concluída sem intercorrências.'),
        clinicId: Value(cClinica2),
        isSynced: const Value(true),
      ),
      AppointmentsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000208',
        patientId: const Value(_p5),
        patientName: 'Pedro Henrique Sousa Lima',
        doctorId: const Value(_uProf1),
        doctorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        startTime: today.subtract(const Duration(days: 2)).add(const Duration(hours: 14)),
        endTime: today.subtract(const Duration(days: 2)).add(const Duration(hours: 15)),
        status: 'noShow',
        procedureName: const Value('Retorno Preventivo'),
        notes: const Value('Paciente não compareceu; reagendado para amanhã.'),
        clinicId: Value(cClinica1),
        isSynced: const Value(true),
      ),
    ];

    for (final a in demoAppointments) {
      await db.into(db.appointmentsLocal).insertOnConflictUpdate(a);
    }

    // 5. Lista de espera
    final demoWaitList = [
      WaitListLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000301',
        patientId: _p6,
        patientName: 'Francisca das Chagas Nogueira',
        clinicId: cAdulto2,
        priority: 'Alta',
        specialty: 'Prótese Removível',
        observation: const Value('Necessita ajuste e reembasamento de prótese superior.'),
        createdAt: today.subtract(const Duration(days: 4)),
        isSynced: const Value(true),
      ),
      WaitListLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000302',
        patientId: _p4,
        patientName: 'José Raimundo Almeida Silva',
        clinicId: cAdulto1,
        priority: 'Média',
        specialty: 'Periodontia',
        observation: const Value('Continuidade de raspagem subgengival nos quadrantes inferiores.'),
        createdAt: today.subtract(const Duration(days: 2)),
        isSynced: const Value(true),
      ),
    ];
    for (final w in demoWaitList) {
      await db.into(db.waitListLocal).insertOnConflictUpdate(w);
    }

    // 6. Odontogramas (chave = patientId)
    Future<void> saveSheet(String key, Map<String, dynamic> data) async {
      await db.into(db.odontogramLocal).insertOnConflictUpdate(
            OdontogramLocalCompanion.insert(
              patientId: key,
              dataJson: jsonEncode(data),
              lastUpdated: now,
              isSynced: const Value(true),
            ),
          );
    }

    await saveSheet(_p1, {
      'id': '${kDemoOfflineIdPrefix}000000000401',
      'patientId': _p1,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno1,
      'teeth': [
        {'toothNumber': 36, 'surfaces': ['occlusal', 'mesial'], 'condition': 'endodontic', 'observation': 'Pulpite irreversível em tratamento endodôntico'},
        {'toothNumber': 16, 'surfaces': ['occlusal'], 'condition': 'restored', 'observation': 'Restauração em resina composta satisfatória'},
        {'toothNumber': 26, 'surfaces': ['occlusal', 'distal'], 'condition': 'decayed', 'observation': 'Lesão cariosa ativa em dentina'},
        {'toothNumber': 46, 'surfaces': ['occlusal'], 'condition': 'restored', 'observation': 'Restauração oclusal antiga'},
      ],
    });

    await saveSheet(_p2, {
      'id': '${kDemoOfflineIdPrefix}000000000402',
      'patientId': _p2,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno2,
      'teeth': [
        {'toothNumber': 55, 'surfaces': ['occlusal'], 'condition': 'decayed', 'observation': 'Cárie incipiente em sulco oclusal'},
        {'toothNumber': 75, 'surfaces': ['occlusal', 'distal'], 'condition': 'restored', 'observation': 'CIV restaurador'},
        {'toothNumber': 16, 'surfaces': ['occlusal'], 'condition': 'healthy', 'observation': 'Indicação de selante preventivo'},
      ],
    });

    await saveSheet(_p3, {
      'id': '${kDemoOfflineIdPrefix}000000000403',
      'patientId': _p3,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno1,
      'teeth': [
        {'toothNumber': 13, 'surfaces': ['occlusal'], 'condition': 'restored', 'observation': 'Faceta de desgaste por bruxismo'},
        {'toothNumber': 23, 'surfaces': ['occlusal'], 'condition': 'restored', 'observation': 'Guia canina reestabelecida'},
        {'toothNumber': 37, 'surfaces': ['occlusal'], 'condition': 'healthy', 'observation': 'Sem lesão ativa'},
      ],
    });

    await saveSheet(_p4, {
      'id': '${kDemoOfflineIdPrefix}000000000404',
      'patientId': _p4,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno2,
      'teeth': [
        {'toothNumber': 15, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausência dentária — espaço protético PPR'},
        {'toothNumber': 16, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausência dentária — espaço protético PPR'},
        {'toothNumber': 26, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausência dentária'},
        {'toothNumber': 36, 'surfaces': ['occlusal'], 'condition': 'prosthesis', 'observation': 'Coroa metalocerâmica adaptada'},
        {'toothNumber': 47, 'surfaces': ['mesial'], 'condition': 'decayed', 'observation': 'Cárie radicular inicial'},
      ],
    });

    await saveSheet(_p5, {
      'id': '${kDemoOfflineIdPrefix}000000000405',
      'patientId': _p5,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno1,
      'teeth': [
        {'toothNumber': 16, 'surfaces': ['occlusal'], 'condition': 'decayed', 'observation': 'Lesão cariosa oclusal média'},
        {'toothNumber': 46, 'surfaces': ['occlusal'], 'condition': 'restored', 'observation': 'Resina composta classe I'},
      ],
    });

    await saveSheet(_p6, {
      'id': '${kDemoOfflineIdPrefix}000000000406',
      'patientId': _p6,
      'updatedAt': now.toIso8601String(),
      'updatedBy': _uAluno2,
      'teeth': [
        {'toothNumber': 14, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausente'},
        {'toothNumber': 15, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausente'},
        {'toothNumber': 24, 'surfaces': ['occlusal'], 'condition': 'prosthesis', 'observation': 'Pilar de prótese parcial'},
        {'toothNumber': 25, 'surfaces': ['occlusal'], 'condition': 'missing', 'observation': 'Ausente'},
      ],
    });

    // 7. Fichas de Anamnese (`endo_anamnese_<id>` e `anamneseLocal`)
    final anamP1 = {
      'paciente': 'Maria Clara Oliveira Santos',
      'aluno': 'Mariana Costa (Aluna)',
      'ultimoExameMedico': '02/2026',
      'motivoExame': 'Acompanhamento cardiológico de rotina',
      'medicamentosAtuais': 'Losartana Potássica 50 mg',
      'posologia': '1 comprimido pela manhã',
      'outrasInfo': 'Alergia confirmada à Penicilina e Amoxicilina (urticária).',
      'queixaPrincipal': 'Dor intensa ao frio e à mastigação no dente 36 há 5 dias.',
      'sistemico': {
        'cardiacos': {'sim': false, 'qual': ''},
        'digestivos': {'sim': false, 'qual': ''},
        'figado': {'sim': false, 'qual': ''},
        'sinusite': {'sim': false},
        'pressao': {'qual': '130x80 mmHg (Hipertensão controlada)', 'usaMeds': true},
        'neurologicos': {'sim': false, 'qual': ''},
        'coagulacao': {'sim': false, 'qual': ''},
        'diabetes': {'sim': false, 'controlada': ''},
        'gravidez': {'sim': false, 'mes': ''},
        'alergia': {'sim': true, 'qual': 'Penicilina / Amoxicilina'},
      },
      'dentalPassada': {
        'tratamentoAnterior': {'sim': true, 'qual': 'Restaurações em molares', 'tempo': '2 anos'},
        'dorPreTratamento': {'sim': false, 'comoEra': '', 'controlada': ''},
      },
      'dentalAtual': {
        'tratamentoRecente': {'sim': true, 'qual': 'Abertura coronária no dente 36'},
        'dorAposTratamento': {'sim': false, 'controladaMeds': ''},
      },
      'dor': 'Presente',
      'estimulo': 'Provocada',
      'localizacao': 'Localizada',
      'frequencia': 'Intermitente',
      'intensidade': 'Aguda',
      'provocadaPor': ['Frio', 'Alimentos'],
      'duracao': 'Minutos',
    };
    await saveSheet('endo_anamnese_$_p1', anamP1);

    final anamP3 = {
      'paciente': 'Ana Beatriz Costa Ribeiro',
      'aluno': 'Mariana Costa (Aluna)',
      'ultimoExameMedico': '01/2026',
      'motivoExame': 'Check-up anual',
      'medicamentosAtuais': 'Nenhum',
      'posologia': '',
      'outrasInfo': 'Relata apertamento dentário noturno e estalidos em ATM direita.',
      'queixaPrincipal': 'Dor em musculatura mastigatória ao acordar e cefaleia temporal.',
      'sistemico': {
        'cardiacos': {'sim': false, 'qual': ''},
        'digestivos': {'sim': false, 'qual': ''},
        'figado': {'sim': false, 'qual': ''},
        'sinusite': {'sim': true},
        'pressao': {'qual': '120x80 mmHg', 'usaMeds': false},
        'neurologicos': {'sim': false, 'qual': ''},
        'coagulacao': {'sim': false, 'qual': ''},
        'diabetes': {'sim': false, 'controlada': ''},
        'gravidez': {'sim': false, 'mes': ''},
        'alergia': {'sim': false, 'qual': ''},
      },
      'dor': 'Presente',
      'estimulo': 'Espontânea',
      'localizacao': 'Irradiada',
      'frequencia': 'Intermitente',
      'intensidade': 'Latente',
      'provocadaPor': ['Mastigação'],
      'duracao': 'Horas',
    };
    await saveSheet('endo_anamnese_$_p3', anamP3);

    final anamP4 = {
      'paciente': 'José Raimundo Almeida Silva',
      'aluno': 'Gabriel Nogueira (Aluno)',
      'ultimoExameMedico': '03/2026',
      'motivoExame': 'Controle glicêmico',
      'medicamentosAtuais': 'Metformina 850 mg',
      'posologia': '1 comprimido após almoço e jantar',
      'outrasInfo': 'HbA1c recente 6,7%. Solicitar glicemia capilar antes de procedimentos invasivos.',
      'queixaPrincipal': 'Sangramento gengival na escovação e necessidade de repor dentes posteriores.',
      'sistemico': {
        'cardiacos': {'sim': false, 'qual': ''},
        'digestivos': {'sim': false, 'qual': ''},
        'figado': {'sim': false, 'qual': ''},
        'sinusite': {'sim': false},
        'pressao': {'qual': '125x80 mmHg', 'usaMeds': false},
        'neurologicos': {'sim': false, 'qual': ''},
        'coagulacao': {'sim': false, 'qual': ''},
        'diabetes': {'sim': true, 'controlada': 'Sim (Metformina 850 mg)'},
        'gravidez': {'sim': false, 'mes': ''},
        'alergia': {'sim': false, 'qual': ''},
      },
      'dor': 'Ausente',
      'provocadaPor': <String>[],
    };
    await saveSheet('endo_anamnese_$_p4', anamP4);

    final anamP6 = {
      'paciente': 'Francisca das Chagas Nogueira',
      'aluno': 'Gabriel Nogueira (Aluno)',
      'ultimoExameMedico': '02/2026',
      'motivoExame': 'Acompanhamento hipertensão',
      'medicamentosAtuais': 'Enalapril 10 mg + Hidroclorotiazida 25 mg',
      'posologia': '1x ao dia pela manhã',
      'outrasInfo': 'Prótese parcial superior com 7 anos de uso apresentando folga.',
      'queixaPrincipal': 'Dificuldade para mastigar com a prótese superior.',
      'sistemico': {
        'cardiacos': {'sim': true, 'qual': 'Arritmia leve acompanhada'},
        'digestivos': {'sim': false, 'qual': ''},
        'figado': {'sim': false, 'qual': ''},
        'sinusite': {'sim': false},
        'pressao': {'qual': '135x85 mmHg (Controlada)', 'usaMeds': true},
        'neurologicos': {'sim': false, 'qual': ''},
        'coagulacao': {'sim': false, 'qual': ''},
        'diabetes': {'sim': false, 'controlada': ''},
        'gravidez': {'sim': false, 'mes': ''},
        'alergia': {'sim': false, 'qual': ''},
      },
      'dor': 'Ausente',
      'provocadaPor': <String>[],
    };
    await saveSheet('endo_anamnese_$_p6', anamP6);

    // 8. Ficha de Endodontia (`endo_<id>`) para Maria Clara (P1)
    await saveSheet('endo_$_p1', {
      'denteSuspeitoNum': '36',
      'denteControleNum': '35',
      'declinio': 'Lento',
      'suspeitoPositivo': true,
      'suspeitoIntensidade': 3,
      'controlePositivo': true,
      'controleIntensidade': 1,
      'percussaoVPositiva': true,
      'percussaoVIntensidade': 2,
      'percussaoHPositiva': false,
      'percussaoHIntensidade': 0,
      'palpacaoPositiva': false,
      'palpacaoIntensidade': 0,
      'respTermico': 'Dor acentuada ao frio com declínio lento',
      'respPercussao': 'Sensibilidade discreta à percussão vertical',
      'respPalpacao': 'Normal',
      'camaraNormal': true,
      'canalAmplo': true,
      'pericementoAumentado': true,
      'patologiaPulpar': ['Pulpite Irreversível Sintomática'],
      'patologiaPeriapical': ['Periodontite Apical Sintomática'],
      'tratamentoIndicado': ['Biopulpectomia'],
      'canais': [
        {
          'canal': 'MV',
          'pontoRef': 'Cúspide MV',
          'cad': '21.0',
          'cpt': '20.0',
          'x': '0',
          'crd': '21.0',
          'crt': '20.0',
          'iai': '#15',
          'instPatencia': '#10',
          'iaf': '#30',
        },
        {
          'canal': 'ML',
          'pontoRef': 'Cúspide ML',
          'cad': '20.5',
          'cpt': '19.5',
          'x': '0',
          'crd': '20.5',
          'crt': '19.5',
          'iai': '#15',
          'instPatencia': '#10',
          'iaf': '#30',
        },
        {
          'canal': 'D',
          'pontoRef': 'Cúspide DV',
          'cad': '21.5',
          'cpt': '20.5',
          'x': '0',
          'crd': '21.5',
          'crt': '20.5',
          'iai': '#20',
          'instPatencia': '#10',
          'iaf': '#35',
        },
      ],
      'tratamentosExecutados': [
        {
          'data': today.subtract(const Duration(days: 3)).toIso8601String(),
          'intervencao': 'Anestesia, isolamento absoluto, abertura coronária e curativo de demora (Otosporin).',
          'aluno': 'Mariana Costa',
          'visto': 'Prof. Carlos Eduardo',
        },
        {
          'data': today.toIso8601String(),
          'intervencao': 'Odontometria eletrônica e preparo químico-mecânico com NaOCl 2,5% + medicação intracanal Ca(OH)2.',
          'aluno': 'Mariana Costa',
          'visto': 'Prof. Carlos Eduardo',
        },
      ],
    });

    // 9. Ficha de Odontopediatria (`endo_odontopediatria_<id>`) para Lucas (P2)
    await saveSheet('endo_odontopediatria_$_p2', {
      't1_nome_crianca': 'Lucas Gabriel Mendes Ferreira',
      't1_responsavel': 'Carla Mendes Ferreira (Mãe)',
      't1_motivo_consulta': 'Avaliação preventiva e mancha escura no dente posterior',
      't3_q1_liquidos_acucar': 'Sim — diariamente',
      't3_q5_doces': 'Sim — 3x na semana',
      't5_hma_alergia': 'Sim — Dipirona sódica',
      't5_hmat_respiracao': 'Bucal (respirador bucal predominante)',
      't5_hd_bruxismo': 'Não',
      't5_hd_chupeta': 'Não',
      't6_2m_bebidas_adocadas': 'Sim',
      't6_2m_doces_guloseimas': 'Sim',
      't7_ipv_grid': {
        '16': {'V': '1', 'P': '0', 'M': '1', 'D': '0', 'O': '1'},
        '55': {'V': '1', 'P': '0', 'M': '1', 'D': '1', 'O': '1'},
        '11': {'V': '0', 'P': '0', 'M': '0', 'D': '0'},
        '21': {'V': '0', 'P': '0', 'M': '1', 'D': '0'},
        '75': {'V': '1', 'P': '1', 'M': '0', 'D': '0', 'O': '1'},
      },
      't7_isg_grid': {
        '16': {'V': '0', 'P': '0', 'M': '1', 'D': '0'},
        '55': {'V': '1', 'P': '0', 'M': '1', 'D': '0'},
        '11': {'V': '0', 'P': '0', 'M': '0', 'D': '0'},
        '75': {'V': '0', 'P': '0', 'M': '0', 'D': '0'},
      },
      't8_perfil_carie': ['Com experiência de cárie — atividade moderada'],
      't9_mp_oclusao': 'Classe II',
      't9_facial_perfil': 'Convexo',
    });

    // 10. Ficha de DTM (`endo_dtm_<id>`) para Ana Beatriz (P3)
    await saveSheet('endo_dtm_$_p3', {
      'profissional': 'Profa. Dra. Fernanda Lemos',
      'data': '${today.day.toString().padLeft(2, '0')}/${today.month.toString().padLeft(2, '0')}/${today.year}',
      'riscoCarie': 'baixo',
      'riscoOclusal': 'moderado',
      'riscoDtm': 'alto',
      'corAtual': {'anterior': 'A2', 'canino': 'A3', 'posterior': 'A3'},
      'aposClareamento': {'anterior': '', 'canino': '', 'posterior': ''},
      'corPorcelanaResina': {'anterior': 'A2', 'canino': 'A2', 'posterior': 'A3'},
      'tratamentos': [
        {
          'data': '${today.subtract(const Duration(days: 14)).day.toString().padLeft(2, '0')}/${today.subtract(const Duration(days: 14)).month.toString().padLeft(2, '0')}/${today.year}',
          'dente': 'Arcada Sup.',
          'tratamentoRealizado': 'Moldagem funcional para confecção de placa oclusal estabilizadora (Michigan)',
        },
        {
          'data': '${today.day.toString().padLeft(2, '0')}/${today.month.toString().padLeft(2, '0')}/${today.year}',
          'dente': 'Arcada Sup.',
          'tratamentoRealizado': 'Instalação e ajuste oclusal em RC e movimentos excursivos da placa miorrelaxante',
        },
      ],
    });

    // 11. Ficha de PPR (`endo_ppr_<id>`) + Periograma (`peri_<id>`) para José Raimundo (P4)
    await saveSheet('endo_ppr_$_p4', {
      'classificacaoKennedy': 'Classe III modificação 1 (Superior)',
      'conectorMaior': 'Barra palatina dupla',
      'retentoresDiretos': [
        {'dente': '14', 'apoio': 'Distal', 'grampos': 'Circunferencial Akers'},
        {'dente': '17', 'apoio': 'Mesial', 'grampos': 'Circunferencial Akers'},
        {'dente': '25', 'apoio': 'Distal', 'grampos': 'Ação de ponta em T'},
      ],
      'retentoresIndiretos': [
        {'dente': '23', 'tipo': 'Apoio em cíngulo'},
      ],
      'observacoes': 'Aguardar conclusão da terapia periodontal básica antes da moldagem definitiva.',
    });

    await saveSheet('peri_$_p4', {
      'id': '${kDemoOfflineIdPrefix}000000000501',
      'patientId': _p4,
      'date': today.subtract(const Duration(days: 5)).toIso8601String(),
      'tipo': 'primeiro',
      'dentes': [
        {
          'toothNumber': 14,
          'mobilidade': 0,
          'furca': 'N/A',
          'pontos': [
            {'profundidade': 3, 'recessao': 1, 'nivelInsercao': 4, 'sangramento': false, 'supuracao': false, 'placa': true},
            {'profundidade': 2, 'recessao': 0, 'nivelInsercao': 2, 'sangramento': false, 'supuracao': false, 'placa': false},
            {'profundidade': 4, 'recessao': 1, 'nivelInsercao': 5, 'sangramento': true, 'supuracao': false, 'placa': true},
            {'profundidade': 3, 'recessao': 0, 'nivelInsercao': 3, 'sangramento': false, 'supuracao': false, 'placa': false},
            {'profundidade': 2, 'recessao': 0, 'nivelInsercao': 2, 'sangramento': false, 'supuracao': false, 'placa': false},
            {'profundidade': 4, 'recessao': 1, 'nivelInsercao': 5, 'sangramento': true, 'supuracao': false, 'placa': true},
          ],
        },
        {
          'toothNumber': 36,
          'mobilidade': 1,
          'furca': 'I',
          'pontos': [
            {'profundidade': 5, 'recessao': 1, 'nivelInsercao': 6, 'sangramento': true, 'supuracao': false, 'placa': true},
            {'profundidade': 4, 'recessao': 1, 'nivelInsercao': 5, 'sangramento': true, 'supuracao': false, 'placa': true},
            {'profundidade': 5, 'recessao': 1, 'nivelInsercao': 6, 'sangramento': true, 'supuracao': false, 'placa': true},
            {'profundidade': 3, 'recessao': 0, 'nivelInsercao': 3, 'sangramento': false, 'supuracao': false, 'placa': false},
            {'profundidade': 4, 'recessao': 0, 'nivelInsercao': 4, 'sangramento': true, 'supuracao': false, 'placa': true},
            {'profundidade': 4, 'recessao': 1, 'nivelInsercao': 5, 'sangramento': true, 'supuracao': false, 'placa': true},
          ],
        },
      ],
    });

    // 12. TCLEs assinados (`endo_tcle_<id>`)
    for (final pid in [_p1, _p2, _p3, _p4, _p6]) {
      await saveSheet('endo_tcle_$pid', {
        'accepted': true,
        'acceptedAt': today.subtract(const Duration(days: 7)).toIso8601String(),
        'termText':
            'Termo de Consentimento Livre e Esclarecido (TCLE) — Clínicas Escola de Odontologia UFMA.',
        'strokes': <dynamic>[],
      });
    }

    // 13. Evoluções clínicas (no mês atual para alimentar Dashboard e Histórico do Prontuário)
    final demoEvolutions = [
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000601',
        patientId: _p1,
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        clinicName: const Value('Clinica II'),
        description:
            'Realizada anestesia por bloqueio do nervo alveolar inferior (Lidocaína 2% com epinefrina 1:100.000), isolamento absoluto do dente 36, abertura coronária e acesso aos canais MV, ML e D. Paciente assintomática ao final.',
        isSignedByProfessor: const Value(true),
        signedAt: Value(today.subtract(const Duration(days: 3)).add(const Duration(hours: 11))),
        createdAt: today.subtract(const Duration(days: 3)).add(const Duration(hours: 10, minutes: 45)),
        isSynced: const Value(true),
      ),
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000602',
        patientId: _p1,
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        clinicName: const Value('Clinica II'),
        description:
            'Odontometria eletrônica e preparo químico-mecânico dos 3 canais do elemento 36 com irrigação de hipoclorito de sódio 2,5% e EDTA 17%. Medicação intracanal com hidróxido de cálcio PA e selamento provisório em CIV. Retorno em 14 dias para obturação.',
        isSignedByProfessor: const Value(false),
        signedAt: const Value(null),
        createdAt: DateTime(today.year, today.month, today.day, 8, 50),
        isSynced: const Value(true),
      ),
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000603',
        patientId: _p2,
        studentId: const Value(_uAluno2),
        studentName: const Value('Gabriel Nogueira (Aluno)'),
        professorId: const Value(_uProf2),
        professorName: const Value('Profa. Dra. Fernanda Lemos'),
        clinicName: const Value('Clinica de Odontopediatria'),
        description:
            'Exame clínico odontopediátrico completo, preenchimento de IPV (58%) e ISG (25%), orientação de higiene bucal supervisionada à criança e à responsável, e profilaxia profissional com pedra-pomes.',
        isSignedByProfessor: const Value(true),
        signedAt: Value(today.subtract(const Duration(days: 1)).add(const Duration(hours: 11))),
        createdAt: today.subtract(const Duration(days: 1)).add(const Duration(hours: 10)),
        isSynced: const Value(true),
      ),
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000604',
        patientId: _p3,
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf2),
        professorName: const Value('Profa. Dra. Fernanda Lemos'),
        clinicName: const Value('Clinica de DTM'),
        description:
            'Instalação de placa oclusal estabilizadora superior em resina acrílica termopolimerizável. Ajustados contatos bilaterais simultâneos em RC e guias anteriores/caninas. Orientado uso noturno e retorno em 15 dias.',
        isSignedByProfessor: const Value(true),
        signedAt: Value(today.subtract(const Duration(days: 2)).add(const Duration(hours: 16))),
        createdAt: today.subtract(const Duration(days: 2)).add(const Duration(hours: 15, minutes: 30)),
        isSynced: const Value(true),
      ),
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000605',
        patientId: _p4,
        studentId: const Value(_uAluno2),
        studentName: const Value('Gabriel Nogueira (Aluno)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        clinicName: const Value('Clinica Integrada Adulto I'),
        description:
            'Aferida glicemia capilar pré-operatória (118 mg/dL). Realizado periograma inicial e raspagem supra/subgengival no sextante posterior superior direito com curetas Gracey.',
        isSignedByProfessor: const Value(false),
        signedAt: const Value(null),
        createdAt: today.subtract(const Duration(days: 4)).add(const Duration(hours: 15)),
        isSynced: const Value(true),
      ),
      EvolutionsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000606',
        patientId: _p5,
        studentId: const Value(_uAluno1),
        studentName: const Value('Mariana Costa (Aluna)'),
        professorId: const Value(_uProf1),
        professorName: const Value('Prof. Dr. Carlos Eduardo Matos'),
        clinicName: const Value('Clinica I'),
        description:
            'Restauração em resina composta Filtek Z350 cor A2 na face oclusal do dente 46 sob isolamento absoluto. Ajuste oclusal e polimento concluídos.',
        isSignedByProfessor: const Value(true),
        signedAt: Value(today.subtract(const Duration(days: 5)).add(const Duration(hours: 10))),
        createdAt: today.subtract(const Duration(days: 5)).add(const Duration(hours: 9, minutes: 30)),
        isSynced: const Value(true),
      ),
    ];

    for (final e in demoEvolutions) {
      await db.into(db.evolutionsLocal).insertOnConflictUpdate(e);
    }

    // 14. Itens de plano de tratamento locais (para Estatísticas & resumo do prontuário)
    final demoTreatmentItems = [
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000701',
        planId: _p1,
        procedureName: 'Tratamento Endodôntico Molar (36)',
        toothNumber: const Value(36),
        status: 'inProgress',
        isSynced: const Value(true),
      ),
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000702',
        planId: _p1,
        procedureName: 'Restauração Resina Composta OD (26)',
        toothNumber: const Value(26),
        status: 'planned',
        isSynced: const Value(true),
      ),
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000703',
        planId: _p2,
        procedureName: 'Profilaxia e Aplicação Tópica de Flúor',
        toothNumber: const Value(null),
        status: 'completed',
        isSynced: const Value(true),
      ),
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000704',
        planId: _p3,
        procedureName: 'Placa Oclusal Estabilizadora (DTM)',
        toothNumber: const Value(null),
        status: 'completed',
        isSynced: const Value(true),
      ),
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000705',
        planId: _p4,
        procedureName: 'Raspagem Periodontal + PPR Superior',
        toothNumber: const Value(14),
        status: 'inProgress',
        isSynced: const Value(true),
      ),
      TreatmentItemsLocalCompanion.insert(
        id: '${kDemoOfflineIdPrefix}000000000706',
        planId: _p5,
        procedureName: 'Restauração Resina Composta Oclusal (46)',
        toothNumber: const Value(46),
        status: 'completed',
        isSynced: const Value(true),
      ),
    ];

    for (final ti in demoTreatmentItems) {
      await db.into(db.treatmentItemsLocal).insertOnConflictUpdate(ti);
    }
  }

  /// Remove apenas os registros fictícios do Modo Demo Offline, preservando quaisquer
  /// dados reais sincronizados anteriormente no dispositivo.
  static Future<void> cleanup(AppDatabase db) async {
    const likePrefix = '$kDemoOfflineIdPrefix%';

    await (db.delete(db.appointmentsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.waitListLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.odontogramLocal)
          ..where((t) =>
              t.patientId.like(likePrefix) |
              t.patientId.like('%$kDemoOfflineIdPrefix%')))
        .go();
    await (db.delete(db.anamneseLocal)
          ..where((t) => t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.evolutionsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.treatmentItemsLocal)
          ..where((t) => t.id.like(likePrefix) | t.planId.like(likePrefix)))
        .go();
    await (db.delete(db.attachmentsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.patientsLocal)..where((t) => t.id.like(likePrefix))).go();
    await (db.delete(db.usersLocal)..where((t) => t.id.like(likePrefix))).go();
  }
}
