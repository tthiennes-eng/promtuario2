import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';

class AddPatientScreen extends ConsumerStatefulWidget {
  final Patient? patient;
  const AddPatientScreen({super.key, this.patient});

  @override
  ConsumerState<AddPatientScreen> createState() => _AddPatientScreenState();
}

class _AddPatientScreenState extends ConsumerState<AddPatientScreen> {
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = false;

  final _nameController = TextEditingController();
  final _socialNameController = TextEditingController();
  final _cpfController = TextEditingController();
  final _susNumberController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _birthDateController = TextEditingController();
  final _streetController = TextEditingController();
  final _numberController = TextEditingController();
  final _complementController = TextEditingController();
  final _neighborhoodController = TextEditingController();
  final _cityController = TextEditingController();
  final _stateController = TextEditingController();
  final _zipCodeController = TextEditingController();

  DateTime? _selectedBirthDate;
  String _selectedGender = 'M'; // Padrão Masculino
  bool _lgpdConsent = false;

  static final RegExp _emailRegex = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$',
  );

  static bool _isValidCpf(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^\d]'), '');
    if (digits.length != 11) return false;
    if (RegExp(r'^(\d)\1{10}$').hasMatch(digits)) return false;

    int sum = 0;
    for (int i = 0; i < 9; i++) {
      sum += int.parse(digits[i]) * (10 - i);
    }
    int firstDigit = (sum * 10) % 11;
    if (firstDigit == 10) firstDigit = 0;
    if (firstDigit != int.parse(digits[9])) return false;

    sum = 0;
    for (int i = 0; i < 10; i++) {
      sum += int.parse(digits[i]) * (11 - i);
    }
    int secondDigit = (sum * 10) % 11;
    if (secondDigit == 10) secondDigit = 0;
    return secondDigit == int.parse(digits[10]);
  }

  @override
  void initState() {
    super.initState();
    if (widget.patient != null) {
      final p = widget.patient!;
      _nameController.text = p.fullName;
      _socialNameController.text = p.socialName ?? '';
      _cpfController.text = p.cpf;
      _susNumberController.text = p.susNumber ?? '';
      _emailController.text = p.email ?? '';
      _phoneController.text = p.phone ?? '';
      _selectedBirthDate = p.birthDate;
      _birthDateController.text = DateFormat('dd/MM/yyyy').format(p.birthDate);
      _lgpdConsent = p.lgpdConsent;
      final normalizedGender = (p.gender ?? '').trim().toLowerCase();
      if (normalizedGender == 'f' ||
          normalizedGender == 'feminino' ||
          normalizedGender == 'fem' ||
          normalizedGender == 'female') {
        _selectedGender = 'F';
      } else if (normalizedGender == 'o' ||
          normalizedGender == 'outro' ||
          normalizedGender == 'other') {
        _selectedGender = 'O';
      } else {
        _selectedGender = 'M';
      }

      if (p.address != null) {
        _streetController.text = p.address!.street;
        _numberController.text = p.address!.number;
        _complementController.text = p.address!.complement ?? '';
        _neighborhoodController.text = p.address!.neighborhood;
        _cityController.text = p.address!.city;
        _stateController.text = p.address!.state;
        _zipCodeController.text = p.address!.zipCode;
      }
    }
  }

  @override
  void dispose() {
    for (var controller in [
      _nameController,
      _socialNameController,
      _cpfController,
      _susNumberController,
      _emailController,
      _phoneController,
      _birthDateController,
      _streetController,
      _numberController,
      _complementController,
      _neighborhoodController,
      _cityController,
      _stateController,
      _zipCodeController,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submitForm() async {
    if (_formKey.currentState!.validate()) {
      setState(() => _isLoading = true);
      final messenger = ScaffoldMessenger.maybeOf(context);

      try {
        final street = _streetController.text.trim();
        final number = _numberController.text.trim();
        final complement = _complementController.text.trim();
        final neighborhood = _neighborhoodController.text.trim();
        final city = _cityController.text.trim();
        final stateCode = _stateController.text.trim().toUpperCase();
        final zipCode = _zipCodeController.text.trim();

        final hasAnyAddress = street.isNotEmpty ||
            number.isNotEmpty ||
            complement.isNotEmpty ||
            neighborhood.isNotEmpty ||
            city.isNotEmpty ||
            stateCode.isNotEmpty ||
            zipCode.isNotEmpty;

        final patient = Patient(
          id: widget.patient?.id ?? const Uuid().v4(),
          fullName: _nameController.text.trim(),
          socialName: _socialNameController.text.trim().isEmpty
              ? null
              : _socialNameController.text.trim(),
          cpf: _cpfController.text.replaceAll(RegExp(r'[^\d]'), ''),
          susNumber:
              _susNumberController.text.replaceAll(RegExp(r'[^\d]'), '').isEmpty
              ? null
              : _susNumberController.text.replaceAll(RegExp(r'[^\d]'), ''),
          prontuarioCode: widget.patient?.prontuarioCode,
          registrationOrder: widget.patient?.registrationOrder,
          birthDate: _selectedBirthDate!,
          email: _emailController.text.trim().isEmpty
              ? null
              : _emailController.text.trim(),
          phone: _phoneController.text.trim().isEmpty
              ? null
              : _phoneController.text.trim(),
          gender: _selectedGender,
          address: hasAnyAddress
              ? PatientAddress(
                  street: street,
                  number: number,
                  complement: complement.isEmpty ? null : complement,
                  neighborhood: neighborhood,
                  city: city,
                  state: stateCode,
                  zipCode: zipCode,
                )
              : null,
          createdAt: widget.patient?.createdAt ?? DateTime.now(),
          lgpdConsent: _lgpdConsent,
          isActive: widget.patient?.isActive ?? true,
        );

        if (widget.patient == null) {
          await ref.read(patientViewModelProvider.notifier).addPatient(patient);
        } else {
          await ref
              .read(patientViewModelProvider.notifier)
              .editPatient(patient);
        }

        if (!mounted) return;
        context.pop();
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              widget.patient == null
                  ? 'Paciente cadastrado!'
                  : 'Alterações salvas!',
            ),
            backgroundColor: Colors.green,
          ),
        );
      } catch (e) {
        if (!mounted) return;
        final msg = e.toString().replaceFirst('Exception: ', '');
        messenger?.showSnackBar(
          SnackBar(content: Text('Erro: $msg'), backgroundColor: Colors.red),
        );
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.patient != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(isEditing ? 'Editar Paciente' : 'Admitir Novo Paciente'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Informações Gerais',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF006494),
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 24),

              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _nameController,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: 'Nome Completo',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.person),
                        counterText: '',
                      ),
                      validator: (v) {
                        final trimmed = (v ?? '').trim();
                        if (trimmed.isEmpty) return 'Obrigatório';
                        if (trimmed.length < 2) return 'Informe pelo menos 2 caracteres';
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextFormField(
                      controller: _socialNameController,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: 'Nome Social',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.person_outline),
                        counterText: '',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _cpfController,
                      maxLength: 14,
                      decoration: const InputDecoration(
                        labelText: 'CPF',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.badge),
                        counterText: '',
                      ),
                      validator: (v) {
                        final text = (v ?? '').trim();
                        final digits = text.replaceAll(RegExp(r'[^\d]'), '');
                        if (digits.length != 11) {
                          return 'CPF inválido (11 dígitos)';
                        }
                        if (!_isValidCpf(digits)) {
                          return 'CPF com dígitos verificadores inválidos';
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _susNumberController,
                      keyboardType: TextInputType.number,
                      maxLength: 20,
                      decoration: const InputDecoration(
                        labelText: 'Número do SUS',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.credit_card),
                        counterText: '',
                      ),
                      validator: (v) {
                        final digits =
                            v?.replaceAll(RegExp(r'[^\d]'), '') ?? '';
                        return digits.isEmpty || digits.length == 15
                            ? null
                            : 'O SUS deve conter 15 dígitos';
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 1,
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedGender,
                      decoration: const InputDecoration(
                        labelText: 'Sexo',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'M', child: Text('Masc.')),
                        DropdownMenuItem(value: 'F', child: Text('Fem.')),
                        DropdownMenuItem(value: 'O', child: Text('Outro')),
                      ],
                      onChanged: (v) => setState(() => _selectedGender = v!),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _birthDateController,
                      readOnly: true,
                      onTap: () async {
                        final now = DateTime.now();
                        final initial = _selectedBirthDate != null &&
                                !_selectedBirthDate!.isAfter(now) &&
                                !_selectedBirthDate!.isBefore(DateTime(1900))
                            ? _selectedBirthDate!
                            : now.subtract(const Duration(days: 365 * 20));
                        final date = await showDatePicker(
                          context: context,
                          initialDate: initial,
                          firstDate: DateTime(1900),
                          lastDate: now,
                        );
                        if (date != null && mounted) {
                          setState(() {
                            _selectedBirthDate = date;
                            _birthDateController.text = DateFormat(
                              'dd/MM/yyyy',
                            ).format(date);
                          });
                        }
                      },
                      decoration: const InputDecoration(
                        labelText: 'Nascimento',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.cake),
                      ),
                      validator: (v) => (v == null || v.isEmpty) ? 'Obrigatório' : null,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextFormField(
                      controller: _phoneController,
                      maxLength: 30,
                      decoration: const InputDecoration(
                        labelText: 'Celular/WhatsApp',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.phone),
                        counterText: '',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              TextFormField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'E-mail para contato',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.email),
                  counterText: '',
                ),
                validator: (v) {
                  final trimmed = (v ?? '').trim();
                  if (trimmed.isEmpty) return null;
                  if (!_emailRegex.hasMatch(trimmed)) {
                    return 'E-mail inválido';
                  }
                  return null;
                },
              ),

              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 16),

              // Endereço integrado agora
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _streetController,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: 'Logradouro (Rua/Av)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.map),
                        counterText: '',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 1,
                    child: TextFormField(
                      controller: _numberController,
                      maxLength: 20,
                      decoration: const InputDecoration(
                        labelText: 'Nº',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              TextFormField(
                controller: _complementController,
                maxLength: 100,
                decoration: const InputDecoration(
                  labelText: 'Complemento (Apto, Bloco, Referência)',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _neighborhoodController,
                      maxLength: 100,
                      decoration: const InputDecoration(
                        labelText: 'Bairro',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextFormField(
                      controller: _zipCodeController,
                      maxLength: 12,
                      decoration: const InputDecoration(
                        labelText: 'CEP',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _cityController,
                      maxLength: 100,
                      decoration: const InputDecoration(
                        labelText: 'Cidade',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.location_city),
                        counterText: '',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 1,
                    child: TextFormField(
                      controller: _stateController,
                      maxLength: 2,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'UF',
                        hintText: 'MA',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                      validator: (v) {
                        final trimmed = (v ?? '').trim();
                        if (trimmed.isEmpty) return null;
                        if (!RegExp(r'^[A-Za-z]{2}$').hasMatch(trimmed)) {
                          return 'UF (2 letras)';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),
              Card(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
                ),
                child: CheckboxListTile(
                  value: _lgpdConsent,
                  onChanged: (v) => setState(() => _lgpdConsent = v ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Consentimento LGPD coletado',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Marque apenas se o paciente/responsável autorizou expressamente o tratamento de seus dados clínicos (ou registre depois no TCLE).',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),

              const SizedBox(height: 32),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF006494),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _isLoading ? null : _submitForm,
                  child: _isLoading
                      ? const SizedBox(
                          height: 24,
                          width: 24,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : Text(
                          isEditing
                              ? 'SALVAR ALTERAÇÕES'
                              : 'FINALIZAR ADMISSÃO',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
