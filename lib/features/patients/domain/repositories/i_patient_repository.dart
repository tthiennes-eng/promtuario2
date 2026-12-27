import '../entities/patient.dart';
import '../entities/patient_change_log.dart';

abstract class IPatientRepository {
  Future<List<Patient>> getPatients({int page = 1, String? query, bool throwOnRemoteError = false});
  Future<Patient> getPatientById(String id);
  Future<List<PatientChangeLog>> getPatientHistory(String patientId);
  Future<Patient> createPatient(Patient patient);
  Future<void> updatePatient(Patient patient);
  Future<void> deletePatient(String id);
  Future<void> syncPatients();
  Future<List<Patient>> getLocalPatients({String? query});
}
