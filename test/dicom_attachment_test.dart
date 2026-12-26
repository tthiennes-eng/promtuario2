import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/repositories/i_attachment_repository.dart';
import 'package:promt/features/prontuario/presentation/views/exams_screen.dart';

class _StaticAuthViewModel extends AuthViewModel {
  _StaticAuthViewModel(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _InMemoryAttachmentRepo implements IAttachmentRepository {
  final List<Attachment> items;

  _InMemoryAttachmentRepo(this.items);

  @override
  Future<List<Attachment>> getAttachments(String patientId) async => items;

  @override
  Future<Attachment> uploadAttachment(
    String patientId,
    File file,
    AttachmentType type, {
    String? description,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<bool> syncPendingAttachment(String attachmentId) async => true;

  @override
  Future<void> deleteAttachment(String attachmentId) async {}
}

void main() {
  group('Attachment DICOM support', () {
    test('detects .dcm and .dicom files from localPath or description with remote API URL', () {
      final dcmRemote = Attachment(
        id: 'att-dcm-1',
        patientId: 'pat-1',
        remoteUrl: 'http://192.168.0.10:5000/api/Anexos/att-dcm-1/file',
        type: AttachmentType.xRay,
        description: 'cbct_mandibula_001.dcm',
        createdAt: DateTime(2026, 12, 26),
        isSynced: true,
      );

      expect(dcmRemote.fileExtension, 'dcm');
      expect(dcmRemote.isDicomFile, isTrue);
      expect(dcmRemote.isImageFile, isFalse);
      expect(dcmRemote.isTextFile, isFalse);
      expect(dcmRemote.isDocumentFile, isFalse);

      final dicomLocal = Attachment(
        id: 'att-dcm-2',
        patientId: 'pat-1',
        localPath: '/tmp/exame_panoramica.DICOM',
        type: AttachmentType.xRay,
        description: 'Panorâmica',
        createdAt: DateTime(2026, 12, 26),
      );

      expect(dicomLocal.fileExtension, 'dicom');
      expect(dicomLocal.isDicomFile, isTrue);
      expect(dicomLocal.isImageFile, isFalse);
      expect(dicomLocal.isDocumentFile, isFalse);
    });

    test('recognizes spreadsheet and tiff files as documents', () {
      for (final ext in ['xls', 'xlsx', 'tif', 'tiff']) {
        final att = Attachment(
          id: 'att-$ext',
          patientId: 'pat-1',
          description: 'arquivo.$ext',
          type: AttachmentType.document,
          createdAt: DateTime(2026, 12, 26),
        );
        expect(att.isDocumentFile, isTrue, reason: '.$ext should be recognized as document');
        expect(att.isDicomFile, isFalse);
      }
    });
  });

  group('ExamsScreen DICOM UI', () {
    final professor = User(
      id: 'prof-1',
      name: 'Prof. Odontologia',
      email: 'prof@clinica.edu',
      role: UserRole.professor,
    );

    final dicomAttachment = Attachment(
      id: 'att-dicom',
      patientId: 'pat-1',
      remoteUrl: 'http://192.168.0.10:5000/api/Anexos/att-dicom/file',
      type: AttachmentType.xRay,
      description: 'tomografia_cone_beam.dcm',
      createdAt: DateTime(2026, 12, 26),
      isSynced: true,
    );

    final pdfAttachment = Attachment(
      id: 'att-pdf',
      patientId: 'pat-1',
      remoteUrl: 'http://192.168.0.10:5000/api/Anexos/att-pdf/file',
      type: AttachmentType.document,
      description: 'laudo_radiografico.pdf',
      createdAt: DateTime(2026, 12, 26),
      isSynced: true,
    );

    testWidgets('shows DICOM upload option, filters DICOM under Imagens & opens viewer sheet', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthViewModel(ref, professor)),
            attachmentRepositoryProvider.overrideWithValue(
              _InMemoryAttachmentRepo([dicomAttachment, pdfAttachment]),
            ),
          ],
          child: const MaterialApp(
            home: ExamsScreen(patientId: 'pat-1', patientName: 'Paciente Teste'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Upload sheet shows dedicated DICOM option
      await tester.tap(find.text('Anexar Exame / Arquivo'));
      await tester.pumpAndSettle();
      expect(find.text('Selecionar Exame DICOM (Tomografia / RX)'), findsOneWidget);
      expect(find.text('DCM, DICOM • até 20 MB por arquivo'), findsOneWidget);

      // Dismiss bottom sheet
      Navigator.of(tester.element(find.text('Selecionar Exame DICOM (Tomografia / RX)'))).pop();
      await tester.pumpAndSettle();

      // Filter: Imagens, Radiografias & DICOM includes DICOM and excludes PDF
      await tester.tap(find.text('Imagens, Radiografias & DICOM'));
      await tester.pumpAndSettle();
      expect(find.text('tomografia_cone_beam.dcm'), findsOneWidget);
      expect(find.text('DCM'), findsOneWidget);
      expect(find.text('laudo_radiografico.pdf'), findsNothing);

      // Filter: Arquivos de Texto & Documentos includes PDF and excludes DICOM
      await tester.tap(find.text('Arquivos de Texto & Documentos'));
      await tester.pumpAndSettle();
      expect(find.text('laudo_radiografico.pdf'), findsOneWidget);
      expect(find.text('tomografia_cone_beam.dcm'), findsNothing);

      // Switch back to Todos and open DICOM fullscreen dialog
      await tester.tap(find.text('Todos'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('DCM'));
      await tester.tap(find.text('DCM'));
      await tester.pumpAndSettle();
      expect(find.text('Abrir em Visualizador DICOM'), findsOneWidget);
      expect(find.textContaining('Formato: DICOM (.DCM)'), findsOneWidget);
    });
  });
}
