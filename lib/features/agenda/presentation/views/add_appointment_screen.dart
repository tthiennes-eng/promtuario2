import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/procedures_viewmodel.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/presentation/widgets/absence_badge.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';

class AddAppointmentScreen extends ConsumerStatefulWidget {
  final Clinic? initialClinic;
  final DateTime? initialDateTime;
  final String? initialPatientId;
  final String? initialPatientName;

  const AddAppointmentScreen({
    super.key,
    this.initialClinic,
    this.initialDateTime,
    this.initialPatientId,
    this.initialPatientName,
  });

  @override
  ConsumerState<AddAppointmentScreen> createState() =>
      _AddAppointmentScreenState();
}

class _AddAppointmentScreenState extends ConsumerState<AddAppointmentScreen> {
  final _formKey = GlobalKey<FormState>();

  String? _selectedPatientId;
  String? _selectedPatientName;
  String? _selectedStudentId;
  String? _selectedStudentUserName;
  String? _selectedProfessorId;
  String? _selectedProfessorName;
  String? _selectedClinicId;
  String? _selectedClinicName;
  String? _selectedProcedureName;

  late DateTime _selectedDate;
  late TimeOfDay _startTime;
  final _pairNameController = TextEditingController();
  final _notesController = TextEditingController();
  bool _isSaving = false;

  final List<String> _clinicOptions = [
    'Clinica I',
    'Clinica II',
    'Clinica III',
    'Clinica IV',
    'Clinica V',
    'Clinica Integrada Infantil',
    'Clinica de Emergência',
    'Clinica Integrada Adulto I',
    'Clinica Integrada Adulto II',
    'Clinica de DTM',
    'Clinica de Odontopediatria',
  ];

  final List<String> _defaultProcedures = [
    'Avaliação Geral',
    'Profilaxia (Limpeza)',
    'Exodontia Simples',
    'Exodontia de Terceiro Molar',
    'Restauração de Resina',
    'Tratamento Endodôntico (Canal)',
    'Raspagem Periodontal',
    'Aplicação de Flúor',
    'Radiografia Periapical',
    'Prótese Total',
    'Prótese Parcial Removível',
    'Cirurgia Periodontal',
    'Urgência / Emergência',
  ];

  @override
  void initState() {
    super.initState();
    final localInitial = widget.initialDateTime?.toLocal();
    _selectedDate = localInitial ?? DateTime.now();
    _startTime = localInitial != null
        ? TimeOfDay.fromDateTime(localInitial)
        : const TimeOfDay(hour: 8, minute: 0);

    if (widget.initialPatientId != null && widget.initialPatientId!.trim().isNotEmpty) {
      _selectedPatientId = widget.initialPatientId!.trim();
      _selectedPatientName = widget.initialPatientName?.trim();
    }

    if (widget.initialClinic != null) {
      _selectedClinicName = widget.initialClinic!.name;
      if (_isUuid(widget.initialClinic!.id)) {
        _selectedClinicId = widget.initialClinic!.id;
      } else {
        _selectedClinicId = _deterministicUuid(widget.initialClinic!.name);
      }
    }

    Future.microtask(() {
      if (!mounted) return;
      // Sempre recarrega a lista completa para evitar herdar filtro anterior da tela de Pacientes.
      ref.read(patientViewModelProvider.notifier).refresh();
    });
  }

  String _normalizeSearch(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c');
  }

  String _deterministicUuid(String value) {
    return const Uuid().v5(Namespace.url.value, 'promtuario-clinic:$value');
  }

  String _fallbackDoctorId() {
    if (_isUuid(_selectedStudentId)) return _selectedStudentId!;
    if (_isUuid(_selectedProfessorId)) return _selectedProfessorId!;

    final currentUserId = ref.read(authViewModelProvider).user?.id;
    if (_isUuid(currentUserId)) return currentUserId!;

    return '00000000-0000-0000-0000-000000000000';
  }

  bool _isUuid(String? value) {
    if (value == null || value.isEmpty) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    ).hasMatch(value);
  }

  String? get _effectiveStudentName {
    final pairText = _pairNameController.text.trim();
    if (pairText.isNotEmpty) return pairText;
    final userName = _selectedStudentUserName?.trim();
    if (userName != null && userName.isNotEmpty) return userName;
    return null;
  }

  @override
  void dispose() {
    _pairNameController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final patientsAsync = ref.watch(patientViewModelProvider);
    final usersAsync = ref.watch(activeUsersLookupProvider);
    final clinicsAsync = ref.watch(clinicsViewModelProvider);
    final proceduresAsync = ref.watch(proceduresViewModelProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Novo Agendamento')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Local e Paciente',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.blueGrey,
                ),
              ),
              const SizedBox(height: 16),

              Builder(
                builder: (context) {
                  final activeLoadedClinics = (clinicsAsync.valueOrNull ?? const <Clinic>[])
                      .where((c) => c.isActive)
                      .toList();
                  final uniqueByKey = <String, String>{};
                  for (final clinic in activeLoadedClinics) {
                    final key = Clinic.normalizeName(clinic.name);
                    if (key.isNotEmpty) uniqueByKey.putIfAbsent(key, () => clinic.name);
                  }
                  // Só recorre à lista estática _clinicOptions quando ainda não há clínicas ativas carregadas
                  if (uniqueByKey.isEmpty) {
                    for (final option in _clinicOptions) {
                      final key = Clinic.normalizeName(option);
                      if (key.isNotEmpty) uniqueByKey.putIfAbsent(key, () => option);
                    }
                  }
                  String? effectiveSelected = _selectedClinicName;
                  if (effectiveSelected != null) {
                    final key = Clinic.normalizeName(effectiveSelected);
                    effectiveSelected = uniqueByKey[key];
                  }
                  final sortedNames = uniqueByKey.values.toList()
                    ..sort(Clinic.compareNames);

                  return DropdownButtonFormField<String>(
                    key: ValueKey('appt_clinic_${effectiveSelected ?? ''}'),
                    initialValue: effectiveSelected,
                    isExpanded: true,
                    hint: const Text('Selecione a Clínica'),
                    decoration: const InputDecoration(
                      labelText: 'Clínica de Atendimento',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.local_hospital),
                    ),
                    items: sortedNames
                        .map(
                          (name) =>
                              DropdownMenuItem(value: name, child: Text(name)),
                        )
                        .toList(),
                    onChanged: (name) {
                      setState(() {
                        _selectedClinicName = name;
                        _selectedClinicId = name == null
                            ? null
                            : _deterministicUuid(name);
                        clinicsAsync.whenData((list) {
                          if (name == null) return;
                          final targetKey = Clinic.normalizeName(name);
                          final activeMatch = list
                              .where((c) => c.isActive && Clinic.normalizeName(c.name) == targetKey)
                              .firstOrNull;
                          if (activeMatch != null && _isUuid(activeMatch.id)) {
                            _selectedClinicId = activeMatch.id;
                            return;
                          }
                          _selectedClinicId = _deterministicUuid(name);
                        });
                      });
                    },
                    validator: (v) => v == null
                        ? 'Selecione uma clínica'
                        : (!_isUuid(_selectedClinicId)
                              ? 'A clínica selecionada não possui um ID válido no servidor'
                              : null),
                  );
                },
              ),
              const SizedBox(height: 16),

              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final patients = patientsAsync.valueOrNull ?? const <Patient>[];
                        if (patientsAsync.hasError && patients.isEmpty) {
                          return Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Erro ao carregar pacientes: ${patientsAsync.error}',
                                  style: const TextStyle(color: Colors.red),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: () => ref
                                    .read(patientViewModelProvider.notifier)
                                    .refresh(),
                                icon: const Icon(Icons.refresh),
                                label: const Text('Tentar novamente'),
                              ),
                            ],
                          );
                        }

                        return LayoutBuilder(
                          builder: (context, fieldConstraints) {
                            return Autocomplete<Patient>(
                              displayStringForOption: (p) => p.fullName,
                              initialValue: TextEditingValue(
                                text: _selectedPatientName ?? '',
                              ),
                              optionsBuilder: (textEditingValue) {
                                final raw = textEditingValue.text.trim();
                                if (raw.isEmpty) {
                                  return patients;
                                }
                                final normalizedQuery = _normalizeSearch(raw);
                                final hasLetters = RegExp(r'[a-zA-ZÀ-ÿ]').hasMatch(raw);
                                final queryDigits = hasLetters ? '' : raw.replaceAll(RegExp(r'\D'), '');
                                final queryAlnum = normalizedQuery.replaceAll(RegExp(r'[^a-z0-9]'), '');
                                return patients.where((p) {
                                  final nameMatch = _normalizeSearch(p.fullName).contains(normalizedQuery);
                                  final socialMatch = p.socialName != null &&
                                      p.socialName!.isNotEmpty &&
                                      _normalizeSearch(p.socialName!).contains(normalizedQuery);
                                  final cpfDigits = p.cpf.replaceAll(RegExp(r'\D'), '');
                                  final cpfMatch = p.cpf.contains(raw) ||
                                      (queryDigits.isNotEmpty && cpfDigits.contains(queryDigits));
                                  final codeNorm = _normalizeSearch(p.displayProntuarioCode);
                                  final codeAlnum = codeNorm.replaceAll(RegExp(r'[^a-z0-9]'), '');
                                  final rawCodeNorm = p.prontuarioCode != null
                                      ? _normalizeSearch(p.prontuarioCode!)
                                      : '';
                                  final prontuarioMatch = codeNorm.contains(normalizedQuery) ||
                                      (rawCodeNorm.isNotEmpty && rawCodeNorm.contains(normalizedQuery)) ||
                                      (queryAlnum.isNotEmpty && codeAlnum.contains(queryAlnum));
                                  return nameMatch || socialMatch || cpfMatch || prontuarioMatch;
                                });
                              },
                              onSelected: (p) => setState(() {
                                _selectedPatientId = p.id;
                                _selectedPatientName = p.fullName;
                              }),
                              optionsViewBuilder: (context, onSelected, options) {
                                return Align(
                                  alignment: Alignment.topLeft,
                                  child: Material(
                                    elevation: 6,
                                    borderRadius: BorderRadius.circular(10),
                                    color: Theme.of(context).colorScheme.surface,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: 260,
                                        maxWidth: fieldConstraints.maxWidth,
                                      ),
                                      child: ListView.separated(
                                        padding: const EdgeInsets.symmetric(vertical: 4),
                                        shrinkWrap: true,
                                        itemCount: options.length,
                                        separatorBuilder: (_, __) => const Divider(height: 1),
                                        itemBuilder: (context, index) {
                                          final p = options.elementAt(index);
                                          final subtitleParts = <String>[
                                            'Prontuário: ${p.displayProntuarioCode}',
                                            if (p.socialName != null && p.socialName!.trim().isNotEmpty)
                                              'Nome social: ${p.socialName!.trim()}',
                                            if (p.cpf.trim().isNotEmpty) 'CPF: ${p.cpf}',
                                          ];
                                          return ListTile(
                                            dense: true,
                                            leading: Icon(
                                              Icons.person_outline,
                                              size: 20,
                                              color: Theme.of(context).colorScheme.primary,
                                            ),
                                            title: Text(
                                              p.fullName,
                                              style: const TextStyle(fontWeight: FontWeight.w600),
                                            ),
                                            subtitle: subtitleParts.isNotEmpty
                                                ? Text(
                                                    subtitleParts.join(' • '),
                                                    style: const TextStyle(fontSize: 12),
                                                  )
                                                : null,
                                            onTap: () => onSelected(p),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                );
                              },
                              fieldViewBuilder:
                                  (context, controller, focusNode, onFieldSubmitted) {
                                    return TextFormField(
                                      controller: controller,
                                      focusNode: focusNode,
                                      decoration: InputDecoration(
                                        labelText: 'Pesquisar Paciente (Nome, CPF ou Prontuário)',
                                        border: const OutlineInputBorder(),
                                        prefixIcon: const Icon(Icons.person_search),
                                        hintText: patients.isEmpty && patientsAsync.isLoading
                                            ? 'Carregando pacientes...'
                                            : 'Clique ou digite nome, CPF ou nº do prontuário...',
                                        suffixIcon: patientsAsync.isLoading
                                            ? const Padding(
                                                padding: EdgeInsets.all(12),
                                                child: SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child: CircularProgressIndicator(strokeWidth: 2),
                                                ),
                                              )
                                            : IconButton(
                                                tooltip: 'Recarregar lista de pacientes',
                                                icon: const Icon(Icons.refresh, size: 20),
                                                onPressed: () => ref
                                                    .read(patientViewModelProvider.notifier)
                                                    .refresh(),
                                              ),
                                      ),
                                      onChanged: (val) {
                                        if (val != _selectedPatientName) {
                                          setState(() {
                                            _selectedPatientId = null;
                                            _selectedPatientName = null;
                                          });
                                        }
                                      },
                                      validator: (v) => _selectedPatientId == null
                                          ? 'Selecione um paciente da lista'
                                          : null,
                                    );
                                  },
                            );
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: () async {
                      await context.push('/dashboard/patients/add');
                      if (mounted) {
                        ref.read(patientViewModelProvider.notifier).refresh();
                      }
                    },
                    icon: const Icon(Icons.person_add),
                    tooltip: 'Novo Paciente',
                  ),
                ],
              ),

              if (_selectedPatientId != null)
                Builder(
                  builder: (context) {
                    final absence = ref.watch(patientAbsenceMapProvider)[_selectedPatientId!];
                    if (absence == null || !absence.hasAbsences) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: AbsenceBadge(summary: absence, detailed: true),
                    );
                  },
                ),

              const SizedBox(height: 32),
              const Text(
                'Responsáveis',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.blueGrey,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Opcional: você pode deixar o aluno em aberto para que ele clique em "Assumir Atendimento" na Agenda quando o paciente chegar.',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),

              Builder(
                builder: (context) {
                  final users = usersAsync.valueOrNull ?? const <User>[];
                  final students = users
                      .where((u) => u.isActive && u.role == UserRole.aluno)
                      .toList();
                  return Autocomplete<User>(
                    initialValue: TextEditingValue(text: _selectedStudentUserName ?? ''),
                    displayStringForOption: (u) => u.name,
                    optionsBuilder: (textEditingValue) {
                      final raw = textEditingValue.text.trim();
                      if (raw.isEmpty) return students;
                      final q = _normalizeSearch(raw);
                      return students.where(
                        (u) =>
                            _normalizeSearch(u.name).contains(q) ||
                            _normalizeSearch(u.email).contains(q),
                      );
                    },
                    onSelected: (u) => setState(() {
                      final previousName = _selectedStudentUserName?.trim() ?? '';
                      final currentPair = _pairNameController.text.trim();
                      _selectedStudentId = u.id;
                      _selectedStudentUserName = u.name;
                      if (currentPair.isEmpty || currentPair == previousName) {
                        _pairNameController.text = u.name;
                      }
                    }),
                    fieldViewBuilder:
                        (context, controller, focusNode, onFieldSubmitted) {
                          return TextFormField(
                            controller: controller,
                            focusNode: focusNode,
                            decoration: InputDecoration(
                              labelText: 'Aluno Responsável (Opcional)',
                              hintText: usersAsync.isLoading
                                  ? 'Carregando alunos...'
                                  : 'Selecione o login do aluno (ou deixe em branco)',
                              helperText: _selectedStudentId != null
                                  ? 'Prontuário será liberado automaticamente para este aluno.'
                                  : 'Sem aluno vinculado: poderá ser assumido na chegada do paciente.',
                              border: const OutlineInputBorder(),
                              prefixIcon: const Icon(Icons.school_outlined),
                              suffixIcon: usersAsync.isLoading
                                  ? const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      ),
                                    )
                                  : (controller.text.isNotEmpty || _selectedStudentId != null
                                      ? IconButton(
                                          tooltip: 'Limpar aluno selecionado',
                                          icon: const Icon(Icons.close, size: 18),
                                          onPressed: () {
                                            final prevName = _selectedStudentUserName?.trim() ?? '';
                                            controller.clear();
                                            setState(() {
                                              _selectedStudentId = null;
                                              _selectedStudentUserName = null;
                                              if (_pairNameController.text.trim() == prevName) {
                                                _pairNameController.clear();
                                              }
                                            });
                                          },
                                        )
                                      : null),
                            ),
                            onChanged: (val) {
                              if (val.trim() != (_selectedStudentUserName ?? '').trim()) {
                                setState(() {
                                  _selectedStudentId = null;
                                  _selectedStudentUserName = null;
                                });
                              }
                            },
                          );
                        },
                  );
                },
              ),
              const SizedBox(height: 16),

              TextFormField(
                controller: _pairNameController,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'Nome da Dupla (Opcional)',
                  hintText: 'Ex.: João Silva / Maria Souza (exibido na Agenda e Linha do Tempo)',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.group_outlined),
                  counterText: '',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),

              Builder(
                builder: (context) {
                  final users = usersAsync.valueOrNull ?? const <User>[];
                  final professors = users
                      .where(
                        (u) =>
                            u.isActive &&
                            (u.role == UserRole.professor ||
                                u.role == UserRole.coordenador),
                      )
                      .toList();
                  return Autocomplete<User>(
                    initialValue: TextEditingValue(text: _selectedProfessorName ?? ''),
                    displayStringForOption: (u) => u.name,
                    optionsBuilder: (textEditingValue) {
                      final raw = textEditingValue.text.trim();
                      if (raw.isEmpty) return professors;
                      final q = _normalizeSearch(raw);
                      return professors.where(
                        (u) => _normalizeSearch(u.name).contains(q),
                      );
                    },
                    onSelected: (u) => setState(() {
                      _selectedProfessorId = u.id;
                      _selectedProfessorName = u.name;
                    }),
                    fieldViewBuilder:
                        (context, controller, focusNode, onFieldSubmitted) {
                          return TextFormField(
                            controller: controller,
                            focusNode: focusNode,
                            decoration: InputDecoration(
                              labelText: 'Professor Supervisor',
                              hintText: usersAsync.isLoading
                                  ? 'Carregando professores...'
                                  : 'Digite o nome do professor',
                              border: const OutlineInputBorder(),
                              prefixIcon: const Icon(Icons.verified_user_outlined),
                              suffixIcon: usersAsync.isLoading
                                  ? const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      ),
                                    )
                                  : null,
                            ),
                            onChanged: (val) => setState(() {
                              _selectedProfessorName = val;
                              _selectedProfessorId = null;
                            }),
                            validator: (v) => (v == null || v.trim().isEmpty)
                                ? 'Informe o professor'
                                : null,
                          );
                        },
                  );
                },
              ),

              const SizedBox(height: 32),
              const Text(
                'Procedimento e Horário',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.blueGrey,
                ),
              ),
              const SizedBox(height: 16),

              proceduresAsync.when(
                data: (procedures) {
                  final rawOptions = procedures.isEmpty
                      ? _defaultProcedures
                      : procedures.map((p) => p.name.trim()).where((n) => n.isNotEmpty).toList();
                  final allOptions = <String>{...rawOptions}.toList();
                  if (_selectedProcedureName != null &&
                      _selectedProcedureName!.isNotEmpty &&
                      !allOptions.contains(_selectedProcedureName)) {
                    allOptions.insert(0, _selectedProcedureName!);
                  }
                  final effectiveValue = allOptions.contains(_selectedProcedureName)
                      ? _selectedProcedureName
                      : null;

                  return DropdownButtonFormField<String>(
                    initialValue: effectiveValue,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Procedimento Previsto',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.medical_services_outlined),
                    ),
                    items: allOptions
                        .map(
                          (name) =>
                              DropdownMenuItem(value: name, child: Text(name)),
                        )
                        .toList(),
                    onChanged: (val) =>
                        setState(() => _selectedProcedureName = val),
                    validator: (v) =>
                        v == null ? 'Selecione o procedimento' : null,
                  );
                },
                loading: () => const LinearProgressIndicator(),
                error: (_, __) => const Text('Erro ao carregar procedimentos'),
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () async {
                        final firstDate = DateTime(2000);
                        final lastDate = DateTime(2100);
                        final clampedInitial = _selectedDate.isBefore(firstDate)
                            ? firstDate
                            : (_selectedDate.isAfter(lastDate) ? lastDate : _selectedDate);
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: clampedInitial,
                          firstDate: firstDate,
                          lastDate: lastDate,
                        );
                        if (picked != null && mounted) {
                          setState(() => _selectedDate = picked);
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Data',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.calendar_today),
                        ),
                        child: Text(
                          DateFormat('dd/MM/yyyy').format(_selectedDate),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: InkWell(
                      onTap: () async {
                        final picked = await showTimePicker(
                          context: context,
                          initialTime: _startTime,
                        );
                        if (picked != null && mounted) {
                          setState(() => _startTime = picked);
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Hora',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.access_time),
                        ),
                        child: Text(
                          '${_startTime.hour.toString().padLeft(2, '0')}:${_startTime.minute.toString().padLeft(2, '0')}',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              TextFormField(
                controller: _notesController,
                decoration: const InputDecoration(
                  labelText: 'Observações Adicionais',
                  border: OutlineInputBorder(),
                ),
                maxLines: 2,
              ),
              const SizedBox(height: 18),

              Builder(
                builder: (context) {
                  final conflicts = _currentConflicts(watch: true);
                  if (conflicts.isEmpty) return const SizedBox.shrink();
                  final danger = AppTheme.dangerColor(context);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 18),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: danger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: danger.withValues(alpha: 0.5)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.event_busy_rounded, color: danger, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Conflito de Horário Detectado (${conflicts.length})',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                  color: danger,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ...conflicts.map(
                          (c) => Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              '• ${c.message}',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              const SizedBox(height: 8),

              FilledButton.icon(
                onPressed: _isSaving ? null : _saveAppointment,
                icon: _isSaving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.check_circle_outline),
                label: Text(
                  _isSaving ? 'Salvando...' : 'Salvar Agendamento',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.all(20),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<ScheduleConflict> _currentConflicts({required bool watch}) {
    if (_selectedClinicId == null && (_selectedClinicName == null || _selectedClinicName!.isEmpty)) {
      return const [];
    }
    final allAppts = (watch
            ? ref.watch(allAppointmentsProvider)
            : ref.read(allAppointmentsProvider))
        .valueOrNull ??
        const <Appointment>[];
    final availableClinics = <Clinic>[
      ...((watch
              ? ref.watch(clinicsViewModelProvider)
              : ref.read(clinicsViewModelProvider))
          .valueOrNull ??
          const <Clinic>[])
          .where((c) => c.isActive),
      ...(watch
          ? ref.watch(appointmentViewModelProvider)
          : ref.read(appointmentViewModelProvider))
          .clinics
          .where((c) => c.isActive),
    ];
    final targetKey = Clinic.normalizeName(_selectedClinicName ?? '');
    Clinic? matchedClinic;
    for (final c in availableClinics) {
      if (c.id == _selectedClinicId ||
          (targetKey.isNotEmpty && Clinic.normalizeName(c.name) == targetKey)) {
        matchedClinic = c;
        break;
      }
    }
    final start = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _startTime.hour,
      _startTime.minute,
    );
    final slotMinutes = matchedClinic?.slotDurationMinutesSafe ?? 60;
    final end = start.add(Duration(minutes: slotMinutes));

    return detectScheduleConflicts(
      start: start,
      end: end,
      clinicId: matchedClinic?.id ?? _selectedClinicId ?? '',
      clinicName: _selectedClinicName,
      clinicCapacity: matchedClinic?.capacity ?? 1,
      existingAppointments: allAppts,
      patientId: _selectedPatientId,
      studentId: _selectedStudentId,
      studentName: _effectiveStudentName,
      professorId: _selectedProfessorId,
      professorName: _selectedProfessorName,
    );
  }

  void _saveAppointment() async {
    if (_isSaving) return;
    if (_formKey.currentState!.validate()) {
      final conflicts = _currentConflicts(watch: false);
      if (conflicts.isNotEmpty) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(child: Text('Conflito de Horário')),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Foram detectados os seguintes conflitos neste horário:'),
                const SizedBox(height: 10),
                ...conflicts.map(
                  (c) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('• ${c.message}', style: const TextStyle(fontSize: 13)),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Escolha outro horário ou clique em "Tentar mesmo assim" para enviar ao servidor.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, false),
                child: const Text('Escolher Outro Horário'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogCtx, true),
                child: const Text('Tentar mesmo assim'),
              ),
            ],
          ),
        );
        if (proceed != true || !mounted) return;
      }

      setState(() => _isSaving = true);
      final availableClinics = <Clinic>[
        ...(ref.read(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[]).where((c) => c.isActive),
        ...ref.read(appointmentViewModelProvider).clinics.where((c) => c.isActive),
      ];
      String finalClinicId = _selectedClinicId!;
      final selectedName = _selectedClinicName;
      final targetKey = Clinic.normalizeName(selectedName ?? '');
      Clinic? matchedClinic;
      for (final clinic in availableClinics) {
        if (clinic.id == _selectedClinicId ||
            (targetKey.isNotEmpty && Clinic.normalizeName(clinic.name) == targetKey)) {
          matchedClinic = clinic;
          if (_isUuid(clinic.id)) {
            finalClinicId = clinic.id;
          }
          break;
        }
      }

      final start = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _startTime.hour,
        _startTime.minute,
      );
      final slotMinutes = matchedClinic?.slotDurationMinutesSafe ?? 60;
      final end = start.add(Duration(minutes: slotMinutes));
      final finalDoctorId = _fallbackDoctorId();

      // CRIT-15: resolve o nome do paciente com segurança (evita crash `_selectedPatientName!`)
      final loadedPatients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
      final resolvedPatientName = (_selectedPatientName != null && _selectedPatientName!.trim().isNotEmpty)
          ? _selectedPatientName!.trim()
          : (loadedPatients.where((p) => p.id == _selectedPatientId).firstOrNull?.fullName ?? 'Paciente');

      final effectiveStudentName = _effectiveStudentName;
      final cleanProfessorName = _selectedProfessorName?.trim();
      final resolvedProfessorName =
          (cleanProfessorName == null || cleanProfessorName.isEmpty) ? null : cleanProfessorName;

      final appointment = Appointment(
        id: const Uuid().v4(),
        patientId: _selectedPatientId!,
        patientName: resolvedPatientName,
        doctorId: finalDoctorId,
        doctorName: effectiveStudentName ?? resolvedProfessorName ?? 'Aguardando aluno',
        studentId: _selectedStudentId,
        studentName: effectiveStudentName,
        professorId: _selectedProfessorId,
        professorName: resolvedProfessorName,
        startTime: start,
        endTime: end,
        status: AppointmentStatus.scheduled,
        procedureName: _selectedProcedureName,
        notes: _notesController.text,
        clinicId: finalClinicId,
        clinicName: selectedName,
      );

      try {
        final messenger = ScaffoldMessenger.maybeOf(context);
        await ref
            .read(appointmentViewModelProvider.notifier)
            .schedule(appointment);
        if (!mounted) return;
        context.pop();
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Agendamento salvo com sucesso!'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            behavior: SnackBarBehavior.floating,
            backgroundColor: Colors.red.shade700,
          ),
        );
      } finally {
        if (mounted) setState(() => _isSaving = false);
      }
    }
  }
}
