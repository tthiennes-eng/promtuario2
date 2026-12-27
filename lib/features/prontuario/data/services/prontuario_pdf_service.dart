import 'dart:io';
import 'dart:math' as math;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/core/utils/pdf_font_helper.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';

/// Serviço central de geração de PDFs clínicos do prontuário odontológico.
class ProntuarioPdfService {
  static final _dateFmt = DateFormat('dd/MM/yyyy');
  static final _dateTimeFmt = DateFormat('dd/MM/yyyy HH:mm');

  static Future<Directory> _ensureExportDirectory() async {
    OfflinePolicy.ensureLocalExportAllowed();
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'SIGOdonto_PDFs'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static String _sanitizeFileName(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
  }

  static Future<File> _saveDocument(pw.Document doc, String prefix, String patientName) async {
    final dir = await _ensureExportDirectory();
    final stamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
    final safeName = _sanitizeFileName(patientName);
    final fileName = '${prefix}_${safeName.isEmpty ? "paciente" : safeName}_$stamp.pdf';
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(await doc.save());
    return file;
  }

  static pw.Widget _header(String title, String patientName, {String? subtitle}) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(14),
          decoration: pw.BoxDecoration(
            color: PdfColor.fromHex('#006494'),
            borderRadius: pw.BorderRadius.circular(6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'SIGODONTO UFMA — CLÍNICAS ODONTOLÓGICAS',
                style: pw.TextStyle(
                  color: PdfColors.white,
                  fontSize: 10,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Text(
                title.toUpperCase(),
                style: pw.TextStyle(
                  color: PdfColors.white,
                  fontSize: 16,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              if (subtitle != null && subtitle.isNotEmpty) ...[
                pw.SizedBox(height: 2),
                pw.Text(
                  subtitle,
                  style: const pw.TextStyle(color: PdfColors.white, fontSize: 9),
                ),
              ],
            ],
          ),
        ),
        pw.SizedBox(height: 12),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Paciente: $patientName',
              style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              'Emitido em: ${_dateTimeFmt.format(DateTime.now())}',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          ],
        ),
        pw.Divider(color: PdfColors.grey400),
      ],
    );
  }

  static pw.Widget _signatureFooter(String professionalName) {
    return pw.Column(
      children: [
        pw.SizedBox(height: 36),
        pw.Center(
          child: pw.Column(
            children: [
              pw.Container(width: 240, height: 1, color: PdfColors.black),
              pw.SizedBox(height: 4),
              pw.Text(
                professionalName.isEmpty ? 'Profissional / Professor Supervisor' : professionalName,
                style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
              ),
              pw.Text(
                'Cirurgião-Dentista / CRO',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static Future<File> generatePrescriptionPdf({
    required String patientName,
    required Prescription prescription,
    String? clinicName,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          _header('Receituário Odontológico', patientName, subtitle: clinicName),
          pw.SizedBox(height: 16),
          pw.Text(
            'PRESCRIÇÃO',
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 12),
          ...prescription.items.asMap().entries.map((entry) {
            final idx = entry.key + 1;
            final item = entry.value;
            return pw.Container(
              margin: const pw.EdgeInsets.only(bottom: 12),
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    '$idx. ${item.medicineName} — ${item.dosage}',
                    style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
                  ),
                  if (item.instructions.isNotEmpty) ...[
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'Uso: ${item.instructions}',
                      style: const pw.TextStyle(fontSize: 10),
                    ),
                  ],
                ],
              ),
            );
          }),
          if (prescription.observations != null &&
              prescription.observations!.trim().isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Text(
              'Observações / Recomendações:',
              style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(prescription.observations!, style: const pw.TextStyle(fontSize: 10)),
          ],
          pw.SizedBox(height: 24),
          _signatureFooter(prescription.doctorName),
        ],
      ),
    );
    return _saveDocument(doc, 'receita', patientName);
  }

  static Future<File> generateCertificatePdf({
    required String patientName,
    required MedicalCertificate certificate,
    String? clinicName,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          _header('Atestado Odontológico', patientName, subtitle: clinicName),
          pw.SizedBox(height: 28),
          pw.Text(
            certificate.content,
            style: const pw.TextStyle(fontSize: 12, lineSpacing: 6),
            textAlign: pw.TextAlign.justify,
          ),
          pw.SizedBox(height: 20),
          pw.Text(
            'Dias de afastamento/repouso: ${certificate.daysOfRest} dia(s)',
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
          ),
          if (certificate.cid != null && certificate.cid!.trim().isNotEmpty) ...[
            pw.SizedBox(height: 6),
            pw.Text('CID-10: ${certificate.cid}', style: const pw.TextStyle(fontSize: 10)),
          ],
          pw.SizedBox(height: 28),
          _signatureFooter(certificate.doctorName),
        ],
      ),
    );
    return _saveDocument(doc, 'atestado', patientName);
  }

  static Future<File> generateTreatmentPlanPdf({
    required String patientName,
    required TreatmentPlan plan,
  }) async {
    return generateTreatmentPlansPdf(patientName: patientName, plans: [plan]);
  }

  static Future<File> generateTreatmentPlansPdf({
    required String patientName,
    required List<TreatmentPlan> plans,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          _header('Plano de Tratamento Odontológico', patientName),
          pw.SizedBox(height: 12),
          if (plans.isEmpty)
            pw.Text('Nenhum plano de tratamento registrado.', style: const pw.TextStyle(fontSize: 10))
          else
            for (int pIdx = 0; pIdx < plans.length; pIdx++) ...[
              if (pIdx > 0) pw.SizedBox(height: 18),
              pw.Text(
                plans.length > 1
                    ? 'Plano ${pIdx + 1}: ${plans[pIdx].description}'
                    : 'Descrição: ${plans[pIdx].description}',
                style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold),
              ),
              pw.Text(
                'Status do Plano: ${plans[pIdx].status.name.toUpperCase()}  |  Criado em: ${_dateFmt.format(plans[pIdx].createdAt.toLocal())}',
                style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey800),
              ),
              pw.SizedBox(height: 8),
              if (plans[pIdx].items.isEmpty)
                pw.Text('Nenhum procedimento registrado neste plano.', style: const pw.TextStyle(fontSize: 9))
              else
                pw.TableHelper.fromTextArray(
                  headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
                  headerDecoration: pw.BoxDecoration(color: PdfColor.fromHex('#006494')),
                  cellStyle: const pw.TextStyle(fontSize: 9),
                  headers: const ['#', 'Procedimento', 'Dente', 'Status', 'Observações'],
                  data: plans[pIdx].items.asMap().entries.map((e) {
                    final item = e.value;
                    return [
                      '${e.key + 1}',
                      item.procedureName,
                      item.toothNumber != null ? '${item.toothNumber}' : 'Geral',
                      item.status.name.toUpperCase(),
                      item.observation ?? '-',
                    ];
                  }).toList(),
                ),
            ],
          _signatureFooter('Professor Supervisor / Responsável'),
        ],
      ),
    );
    return _saveDocument(doc, 'plano_tratamento', patientName);
  }

  static PdfColor _pdfColorFromArgb(int argb) {
    final r = ((argb >> 16) & 0xFF) / 255.0;
    final g = ((argb >> 8) & 0xFF) / 255.0;
    final b = (argb & 0xFF) / 255.0;
    return PdfColor(r, g, b);
  }

  static pw.Widget _buildPprArchDiagramWidget(dynamic rawStrokes) {
    final parsedStrokes = <({PdfColor color, List<(double, double)> points})>[];
    if (rawStrokes is List) {
      for (final item in rawStrokes) {
        if (item is! Map) continue;
        final colorVal = (item['color'] as num?)?.toInt() ?? 0xFFD32F2F;
        final ptsRaw = item['points'];
        if (ptsRaw is! List) continue;
        final pts = <(double, double)>[];
        for (final pt in ptsRaw) {
          if (pt is Map && pt['x'] is num && pt['y'] is num) {
            final x = (pt['x'] as num).toDouble();
            final y = (pt['y'] as num).toDouble();
            if (x.isFinite && y.isFinite) {
              pts.add((x.clamp(0.0, 1.0), y.clamp(0.0, 1.0)));
            }
          }
        }
        if (pts.isNotEmpty) {
          parsedStrokes.add((color: _pdfColorFromArgb(colorVal), points: pts));
        }
      }
    }

    const rightHalfTeeth = <List<double>>[
      [13, 20, 22, 24],
      [35, 28, 19, 22],
      [53, 44, 22, 23],
      [66, 65, 25, 21],
      [75, 88, 26, 21],
      [80, 114, 29, 25],
      [82, 143, 28, 25],
      [81, 171, 26, 23],
    ];

    return pw.Container(
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400),
        borderRadius: pw.BorderRadius.circular(4),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Text(
            'Diagrama da Arcada e Delineamento (${parsedStrokes.length} traço(s))',
            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 6),
          pw.CustomPaint(
            size: const PdfPoint(220, 210),
            painter: (PdfGraphics canvas, PdfPoint size) {
              final centerX = size.x / 2;
              final scale = math.min(size.x / 240.0, size.y / 230.0);

              canvas
                ..setFillColor(PdfColors.white)
                ..setStrokeColor(PdfColors.grey700)
                ..setLineWidth(1.0);

              for (final side in const [-1.0, 1.0]) {
                for (final spec in rightHalfTeeth) {
                  final cx = centerX + side * spec[0] * scale;
                  final cy = size.y - (spec[1] + 10) * scale;
                  final rx = (spec[2] * scale) / 2;
                  final ry = (spec[3] * scale) / 2;
                  canvas
                    ..drawEllipse(cx, cy, rx, ry)
                    ..fillAndStrokePath();
                }
              }

              canvas.setLineCap(PdfLineCap.round);
              for (final stroke in parsedStrokes) {
                canvas
                  ..setStrokeColor(stroke.color)
                  ..setFillColor(stroke.color)
                  ..setLineWidth(2.0);
                if (stroke.points.length == 1) {
                  final pt = stroke.points.first;
                  canvas
                    ..drawEllipse(pt.$1 * size.x, size.y - pt.$2 * size.y, 1.5, 1.5)
                    ..fillPath();
                } else {
                  final first = stroke.points.first;
                  canvas.moveTo(first.$1 * size.x, size.y - first.$2 * size.y);
                  for (var i = 1; i < stroke.points.length; i++) {
                    final pt = stroke.points[i];
                    canvas.lineTo(pt.$1 * size.x, size.y - pt.$2 * size.y);
                  }
                  canvas.strokePath();
                }
              }
            },
          ),
        ],
      ),
    );
  }

  static Future<File> generatePprPdf({
    required String patientName,
    required Map<String, dynamic> pprData,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    String field(String key) => (pprData[key] ?? '').toString().trim();

    final maxila = pprData['maxila'] == true;
    final mandibula = pprData['mandibula'] == true;
    final arcada = [
      if (maxila) 'Maxila',
      if (mandibula) 'Mandíbula',
    ].join(' / ');

    final retDiretos = (pprData['retentoresDiretos'] as List? ?? const [])
        .whereType<Map>()
        .where((r) =>
            (r['dente'] ?? '').toString().trim().isNotEmpty ||
            (r['apoio'] ?? '').toString().trim().isNotEmpty ||
            (r['grampos'] ?? '').toString().trim().isNotEmpty)
        .toList();

    final retIndiretos = (pprData['retentoresIndiretos'] as List? ?? const [])
        .whereType<Map>()
        .where((r) =>
            (r['dente'] ?? '').toString().trim().isNotEmpty ||
            (r['tipo'] ?? '').toString().trim().isNotEmpty)
        .toList();

    final planoGuia = (pprData['planoGuia'] as List? ?? const [])
        .whereType<Map>()
        .where((r) =>
            (r['dente'] ?? '').toString().trim().isNotEmpty ||
            (r['local'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria1'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria2'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria3'] ?? '').toString().trim().isNotEmpty)
        .toList();

    final areaRetentiva = (pprData['areaRetentiva'] as List? ?? const [])
        .whereType<Map>()
        .where((r) =>
            (r['dente'] ?? '').toString().trim().isNotEmpty ||
            (r['local'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria1'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria2'] ?? '').toString().trim().isNotEmpty ||
            (r['trajetoria3'] ?? '').toString().trim().isNotEmpty)
        .toList();

    final preparos = pprData['preparos'] is Map
        ? Map<String, dynamic>.from(pprData['preparos'] as Map)
            .entries
            .where((e) => e.value.toString().trim().isNotEmpty)
            .toList()
        : const <MapEntry<String, dynamic>>[];

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          _header('Ficha de Planejamento e Delineamento - PPR', patientName),
          pw.SizedBox(height: 8),
          pw.Text(
            'Arcada: ${arcada.isEmpty ? "Não informada" : arcada}   |   Classificação de Kennedy: ${field("classificacaoKennedy").isEmpty ? "-" : field("classificacaoKennedy")}',
            style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 10),
          pw.Center(child: _buildPprArchDiagramWidget(pprData['desenhoArcada'])),
          pw.SizedBox(height: 10),
          pw.Text('Retentores Diretos', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          if (retDiretos.isEmpty)
            pw.Text('Nenhum retentor direto registrado.', style: const pw.TextStyle(fontSize: 9))
          else
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headers: const ['Dente', 'Apoio', 'Grampos Retenção e Oposição'],
              data: retDiretos
                  .map((r) => [
                        (r['dente'] ?? '').toString(),
                        (r['apoio'] ?? '').toString(),
                        (r['grampos'] ?? '').toString(),
                      ])
                  .toList(),
            ),
          pw.SizedBox(height: 8),
          pw.Text('Retentores Indiretos', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          if (retIndiretos.isEmpty)
            pw.Text('Nenhum retentor indireto registrado.', style: const pw.TextStyle(fontSize: 9))
          else
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headers: const ['Dente', 'Tipo'],
              data: retIndiretos
                  .map((r) => [(r['dente'] ?? '').toString(), (r['tipo'] ?? '').toString()])
                  .toList(),
            ),
          pw.SizedBox(height: 8),
          if (planoGuia.isNotEmpty) ...[
            pw.Text('1.b Plano-Guia (Ponta Analisadora)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8),
              headers: const ['Dente', 'Local', 'Traj. 1', 'Traj. 2', 'Traj. 3'],
              data: planoGuia
                  .map((r) => [
                        (r['dente'] ?? '').toString(),
                        (r['local'] ?? '').toString(),
                        (r['trajetoria1'] ?? '').toString(),
                        (r['trajetoria2'] ?? '').toString(),
                        (r['trajetoria3'] ?? '').toString(),
                      ])
                  .toList(),
            ),
            pw.SizedBox(height: 8),
          ],
          if (areaRetentiva.isNotEmpty) ...[
            pw.Text('1.c Área Retentiva (Ponta Calibradora)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8),
              headers: const ['Dente', 'Local', 'Traj. 1', 'Traj. 2', 'Traj. 3'],
              data: areaRetentiva
                  .map((r) => [
                        (r['dente'] ?? '').toString(),
                        (r['local'] ?? '').toString(),
                        (r['trajetoria1'] ?? '').toString(),
                        (r['trajetoria2'] ?? '').toString(),
                        (r['trajetoria3'] ?? '').toString(),
                      ])
                  .toList(),
            ),
            pw.SizedBox(height: 8),
          ],
          if (preparos.isNotEmpty) ...[
            pw.Text('3. Preparos e Adequações', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headers: const ['Tipo de Preparo', 'Dentes (Face)'],
              data: preparos.map((e) => [e.key, e.value.toString().trim()]).toList(),
            ),
            pw.SizedBox(height: 8),
          ],
          if (field('observacoes').isNotEmpty) ...[
            pw.Text('Observações:', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            pw.Text(field('observacoes'), style: const pw.TextStyle(fontSize: 9)),
          ],
          _signatureFooter(field('professor').isEmpty ? 'Professor Responsável' : field('professor')),
        ],
      ),
    );
    return _saveDocument(doc, 'ficha_ppr', patientName);
  }

  static Future<File> generateDtmPdf({
    required String patientName,
    required Map<String, dynamic> dtmData,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    String field(String key) => (dtmData[key] ?? '').toString().trim();
    String sub(String parent, String key) {
      final m = dtmData[parent];
      if (m is Map) return (m[key] ?? '').toString().trim();
      return '';
    }

    final rawRows = dtmData['tratamentos'];
    final rows = <List<String>>[];
    if (rawRows is List) {
      for (final item in rawRows) {
        if (item is Map) {
          final d = (item['data'] ?? '').toString().trim();
          final dente = (item['dente'] ?? '').toString().trim();
          final trat = (item['tratamentoRealizado'] ?? '').toString().trim();
          if (d.isNotEmpty || dente.isNotEmpty || trat.isNotEmpty) {
            rows.add([d, dente, trat]);
          }
        }
      }
    }

    final prof = field('profissional');
    final subtitleParts = <String>[
      if (prof.isNotEmpty) prof,
      if (field('data').isNotEmpty) 'Data: ${field("data")}',
    ];
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          _header(
            'Ficha Clínica - DTM',
            patientName,
            subtitle: subtitleParts.isEmpty ? null : subtitleParts.join('  |  '),
          ),
          pw.SizedBox(height: 10),
          pw.Text('AVALIAÇÃO DE RISCO (avaliado pela sua dentista)', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.Text('Risco de Cárie: ${field("riscoCarie").isEmpty ? "-" : field("riscoCarie")}', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Risco Oclusal: ${field("riscoOclusal").isEmpty ? "-" : field("riscoOclusal")}', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Risco DTM: ${field("riscoDtm").isEmpty ? "-" : field("riscoDtm")}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 12),
          pw.Text('COR DOS DENTES', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.Text('Cor atual dos dentes — Anterior: ${sub("corAtual", "anterior")} | Canino: ${sub("corAtual", "canino")} | Posterior: ${sub("corAtual", "posterior")}', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Após o clareamento — Anterior: ${sub("aposClareamento", "anterior")} | Canino: ${sub("aposClareamento", "canino")} | Posterior: ${sub("aposClareamento", "posterior")}', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Cor da porcelana ou resina foto — Anterior: ${sub("corPorcelanaResina", "anterior")} | Canino: ${sub("corPorcelanaResina", "canino")} | Posterior: ${sub("corPorcelanaResina", "posterior")}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 14),
          pw.Text('TRATAMENTO REALIZADO', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white),
            headerDecoration: pw.BoxDecoration(color: PdfColor.fromHex('#006494')),
            cellStyle: const pw.TextStyle(fontSize: 9),
            headers: const ['Data', 'Dente', 'TRATAMENTO REALIZADO'],
            data: rows.isEmpty ? const [['-', '-', 'Nenhum tratamento registrado']] : rows,
          ),
          _signatureFooter(prof),
        ],
      ),
    );
    return _saveDocument(doc, 'ficha_dtm', patientName);
  }

  static Future<File> generateOdontopediatriaPdf({
    required String patientName,
    required Map<String, dynamic> data,
  }) async {
    final doc = await PdfFontHelper.createDocument();

    String formatValue(dynamic v) {
      if (v == null) return '';
      if (v is bool) return v ? 'Sim' : 'Não';
      if (v is List) return v.map((e) => e.toString()).where((s) => s.trim().isNotEmpty).join(', ');
      if (v is Map) {
        final entries = <String>[];
        v.forEach((tooth, surfaces) {
          if (surfaces is Map && surfaces.isNotEmpty) {
            final pairs = surfaces.entries
                .where((e) => e.value.toString().trim().isNotEmpty)
                .map((e) => '${e.key}:${e.value}')
                .join(' ');
            if (pairs.isNotEmpty) entries.add('$tooth ($pairs)');
          }
        });
        return entries.join(' | ');
      }
      return v.toString().trim();
    }

    String prettyKey(String rawKey) {
      final parts = rawKey.split('_');
      if (parts.length <= 1) return rawKey;
      return parts.skip(1).join(' ').replaceAll('  ', ' ').trim();
    }

    const topicHeaders = <String, String>{
      't1_': '1. Identificação do Paciente e Termo de Autorização',
      't2_': '2. Parte 1 — Dados da Mãe ou Responsável',
      't3_': '3. Parte 2 — Dieta da Mãe / Responsável',
      't4_': '4. Parte 3 — Pré/Pós-Natal e Higiene Bucal da Criança',
      't5_': '5. História Médica, Comportamento e Hábitos Deletérios',
      't6_': '6. Marcadores de Consumo Alimentar',
      't7_': '7. Índices IPV e ISG',
      't8_': '8. Exame Clínico e Radiográfico',
      't9_': '9. Parte 4 e 5 — Anomalias Dentárias e Avaliação Ortodôntica',
      't10_': '10. Procedimentos Invasivos e Planejamento por Consulta',
    };

    final widgets = <pw.Widget>[
      _header(
        'Ficha Clínica — Odontopediatria',
        patientName,
        subtitle: 'UFMA • Odontopediatria / Clínica Integrada Infantil',
      ),
      pw.SizedBox(height: 10),
    ];

    for (final entry in topicHeaders.entries) {
      final rows = <List<String>>[];
      final matchingKeys = data.keys.where((k) => k.startsWith(entry.key)).toList()..sort();
      for (final k in matchingKeys) {
        final formatted = formatValue(data[k]);
        if (formatted.isNotEmpty) {
          rows.add([prettyKey(k), formatted]);
        }
      }
      if (rows.isEmpty) continue;

      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 10, bottom: 4),
          child: pw.Text(
            entry.value,
            style: pw.TextStyle(
              fontSize: 10.5,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromHex('#006494'),
            ),
          ),
        ),
      );
      widgets.add(
        pw.TableHelper.fromTextArray(
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: PdfColors.white),
          headerDecoration: pw.BoxDecoration(color: PdfColor.fromHex('#006494')),
          cellStyle: const pw.TextStyle(fontSize: 8.5),
          columnWidths: {
            0: const pw.FlexColumnWidth(2),
            1: const pw.FlexColumnWidth(3),
          },
          headers: const ['Campo', 'Registro'],
          data: rows,
        ),
      );
    }

    if (widgets.length == 2) {
      widgets.add(
        pw.Text(
          'Nenhum campo preenchido até o momento.',
          style: const pw.TextStyle(fontSize: 9.5),
        ),
      );
    }

    widgets.add(_signatureFooter((data['t1_aluno'] ?? '').toString()));

    doc.addPage(
      pw.MultiPage(
        maxPages: 200,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => widgets,
      ),
    );
    return _saveDocument(doc, 'ficha_odontopediatria', patientName);
  }

  static pw.Widget? _buildSignatureWidget(dynamic rawStrokes) {
    if (rawStrokes is! List || rawStrokes.isEmpty) return null;
    final strokes = <List<(double, double)>>[];
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final rawStroke in rawStrokes) {
      if (rawStroke is! List) continue;
      final pts = <(double, double)>[];
      for (final pt in rawStroke) {
        if (pt is Map && pt['x'] is num && pt['y'] is num) {
          final x = (pt['x'] as num).toDouble();
          final y = (pt['y'] as num).toDouble();
          if (x.isFinite && y.isFinite) {
            pts.add((x, y));
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
          }
        }
      }
      if (pts.isNotEmpty) strokes.add(pts);
    }
    if (strokes.isEmpty || !minX.isFinite) return null;

    const double boxW = 260;
    const double boxH = 74;
    const double pad = 8;
    final spanX = math.max(1.0, maxX - minX);
    final spanY = math.max(1.0, maxY - minY);
    final scale = math.min((boxW - pad * 2) / spanX, (boxH - pad * 2) / spanY);
    final offsetX = (boxW - spanX * scale) / 2;
    final offsetY = (boxH - spanY * scale) / 2;

    return pw.Container(
      width: boxW,
      padding: const pw.EdgeInsets.all(6),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400),
        borderRadius: pw.BorderRadius.circular(4),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.CustomPaint(
            size: const PdfPoint(boxW - 12, boxH),
            painter: (PdfGraphics canvas, PdfPoint size) {
              canvas
                ..setStrokeColor(PdfColor.fromHex('#0F172A'))
                ..setFillColor(PdfColor.fromHex('#0F172A'))
                ..setLineWidth(1.6)
                ..setLineCap(PdfLineCap.round);

              double mapX(double x) => (x - minX) * scale + offsetX - 6;
              double mapY(double y) => size.y - ((y - minY) * scale + offsetY);

              for (final stroke in strokes) {
                if (stroke.length == 1) {
                  canvas
                    ..drawEllipse(mapX(stroke.first.$1), mapY(stroke.first.$2), 1.2, 1.2)
                    ..fillPath();
                } else {
                  canvas.moveTo(mapX(stroke.first.$1), mapY(stroke.first.$2));
                  for (var i = 1; i < stroke.length; i++) {
                    canvas.lineTo(mapX(stroke[i].$1), mapY(stroke[i].$2));
                  }
                  canvas.strokePath();
                }
              }
            },
          ),
          pw.SizedBox(height: 4),
          pw.Container(width: 210, height: 0.7, color: PdfColors.grey600),
          pw.SizedBox(height: 2),
          pw.Text(
            'Assinatura do Paciente / Responsável',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
          ),
        ],
      ),
    );
  }

  static Future<File> generateTclePdf({
    required String patientName,
    required Map<String, dynamic> tcleData,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    final accepted = tcleData['accepted'] == true;
    final acceptedAt = (tcleData['acceptedAt'] ?? '').toString();
    final text = (tcleData['termText'] ?? '').toString();
    final witness = (tcleData['professionalName'] ?? '').toString();
    final signatureWidget = _buildSignatureWidget(tcleData['strokes']);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          _header('Termo de Consentimento Livre e Esclarecido (TCLE / LGPD)', patientName),
          pw.SizedBox(height: 12),
          pw.Text(text, style: const pw.TextStyle(fontSize: 10, lineSpacing: 4), textAlign: pw.TextAlign.justify),
          pw.SizedBox(height: 16),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: accepted ? PdfColors.green700 : PdfColors.grey500),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Text(
              accepted
                  ? 'CONSENTIMENTO REGISTRADO ELETRONICAMENTE em $acceptedAt'
                  : 'Consentimento ainda não assinado.',
              style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
            ),
          ),
          if (signatureWidget != null) ...[
            pw.SizedBox(height: 18),
            pw.Center(child: signatureWidget),
          ],
          _signatureFooter(witness),
        ],
      ),
    );
    return _saveDocument(doc, 'tcle', patientName);
  }

  static String _humanizeFieldKey(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'^t\d+_'), '')
        .replaceAll('_', ' ')
        .replaceAllMapped(RegExp(r'([a-zà-ú])([A-ZÀ-Ú])'), (m) => '${m[1]} ${m[2]}')
        .trim();
    if (cleaned.isEmpty) return raw;
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }

  static List<String> _extractFilledSheetLines(Map<String, dynamic>? data, {int? maxLines}) {
    if (data == null || data.isEmpty) return const [];
    final lines = <String>[];

    void visit(dynamic value, String prefix) {
      if ((maxLines != null && lines.length >= maxLines) || value == null) return;
      if (value is bool) {
        if (value) lines.add('$prefix: Sim');
        return;
      }
      if (value is num) {
        lines.add('$prefix: $value');
        return;
      }
      if (value is String) {
        final trimmed = value.trim();
        if (trimmed.isNotEmpty && trimmed != 'false' && trimmed != '[]' && trimmed != '{}') {
          lines.add('$prefix: $trimmed');
        }
        return;
      }
      if (value is List) {
        final nonEmpty = <String>[];
        for (final item in value) {
          if (item == null) continue;
          if (item is Map) {
            final parts = <String>[];
            item.forEach((k, v) {
              if (v == null || v == false) return;
              final keyStr = k.toString();
              if (keyStr == 'id' || keyStr == 'strokes' || keyStr == 'points') return;
              final s = v.toString().trim();
              if (s.isNotEmpty && s != 'false') {
                parts.add('${_humanizeFieldKey(keyStr)}: ${v == true ? "Sim" : s}');
              }
            });
            if (parts.isNotEmpty) nonEmpty.add(parts.join(', '));
          } else {
            final s = item.toString().trim();
            if (s.isNotEmpty) nonEmpty.add(s);
          }
        }
        if (nonEmpty.isNotEmpty) {
          if (nonEmpty.length > 4) {
            for (var i = 0; i < nonEmpty.length; i++) {
              if (maxLines != null && lines.length >= maxLines) break;
              lines.add('$prefix [${i + 1}]: ${nonEmpty[i]}');
            }
          } else {
            lines.add('$prefix: ${nonEmpty.join(" | ")}');
          }
        }
        return;
      }
      if (value is Map) {
        value.forEach((k, v) {
          if (maxLines != null && lines.length >= maxLines) return;
          final keyStr = k.toString();
          if (keyStr == 'updatedAt' ||
              keyStr == 'createdAt' ||
              keyStr == 'patientId' ||
              keyStr == 'signaturePoints' ||
              keyStr == 'strokes' ||
              keyStr == 'desenhoArcada') {
            return;
          }
          final label = _humanizeFieldKey(keyStr);
          final nextPrefix = prefix.isEmpty ? label : '$prefix — $label';
          visit(v, nextPrefix);
        });
      }
    }

    visit(data, '');
    return lines;
  }

  static String _formatAddress(PatientAddress? address) {
    if (address == null) return '';
    final streetPart = [
      address.street.trim(),
      if (address.number.trim().isNotEmpty) 'nº ${address.number.trim()}',
      if (address.complement != null && address.complement!.trim().isNotEmpty)
        address.complement!.trim(),
    ].where((s) => s.isNotEmpty).join(', ');
    final cityState = [
      address.city.trim(),
      address.state.trim(),
    ].where((s) => s.isNotEmpty).join('/');
    final parts = [
      if (streetPart.isNotEmpty) streetPart,
      if (address.neighborhood.trim().isNotEmpty) address.neighborhood.trim(),
      if (cityState.isNotEmpty) cityState,
      if (address.zipCode.trim().isNotEmpty) 'CEP ${address.zipCode.trim()}',
    ];
    return parts.join(' — ');
  }

  static Future<File> generateFullProntuarioPdf({
    required Patient patient,
    Map<String, dynamic>? anamnese,
    Map<String, dynamic>? bloodPressure,
    Odontogram? odontogram,
    Map<String, dynamic>? odontogramNotes,
    Map<String, dynamic>? extraoral,
    Map<String, dynamic>? intraoral,
    Map<String, dynamic>? oclusal,
    List<Evolution> evolutions = const [],
    List<TreatmentPlan> plans = const [],
    List<Prescription> prescriptions = const [],
    List<MedicalCertificate> certificates = const [],
    Map<String, dynamic>? tcle,
    Map<String, dynamic>? dtm,
    Map<String, dynamic>? ppr,
    Map<String, dynamic>? endodontia,
    Map<String, dynamic>? periograma,
    Map<String, dynamic>? odontopediatria,
    Map<String, dynamic>? encaminhamentos,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    final age = SafeDateParser.calculateAge(patient.birthDate);
    final formattedAddress = _formatAddress(patient.address);

    final anamneseLines = <String>[];
    if (anamnese != null && anamnese.isNotEmpty) {
      final qp = (anamnese['queixaPrincipal'] ?? '').toString().trim();
      if (qp.isNotEmpty) anamneseLines.add('Queixa Principal: $qp');
      final hda = (anamnese['hda'] ?? anamnese['historiaDoencaAtual'] ?? '').toString().trim();
      if (hda.isNotEmpty) anamneseLines.add('História da Doença Atual: $hda');
      final sistemico = anamnese['sistemico'];
      if (sistemico is Map) {
        sistemico.forEach((k, v) {
          if (v is! Map) return;
          if (k == 'pressao') {
            final qual = (v['qual'] ?? '').toString().trim();
            final usaMeds = v['usaMeds'] == true;
            final afericoes = v['afericoes'];
            final afericoesLines = <String>[];
            if (afericoes is List) {
              for (final item in afericoes) {
                if (item is! Map) continue;
                final q = (item['qual'] ?? '').toString().trim();
                final p = (item['pulso'] ?? '').toString().trim();
                final d = (item['data'] ?? '').toString().trim();
                final h = (item['hora'] ?? '').toString().trim();
                if (q.isEmpty && p.isEmpty && d.isEmpty && h.isEmpty) continue;
                final when = [d, h].where((s) => s.isNotEmpty).join(' ');
                final leitura = [
                  if (q.isNotEmpty) 'PA $q',
                  if (p.isNotEmpty) 'Pulso $p bpm',
                ].join(', ');
                afericoesLines.add(when.isEmpty ? leitura : '$when: $leitura');
              }
            }
            if (afericoesLines.isNotEmpty) {
              final suffix = usaMeds ? ' (usa medicação)' : '';
              anamneseLines.add('Pressão arterial$suffix: ${afericoesLines.join(" | ")}');
            } else if (qual.isNotEmpty || usaMeds) {
              final parts = <String>[
                if (qual.isNotEmpty) qual,
                if (usaMeds) 'usa medicação',
              ];
              anamneseLines.add('Pressão arterial: ${parts.join(" • ")}');
            }
            return;
          }
          if (v['sim'] == true || v['sim'] == 'true') {
            final detalhe = (v['qual'] ?? v['obs'] ?? v['controlada'] ?? v['periodo'] ?? v['mes'] ?? '').toString().trim();
            anamneseLines.add(detalhe.isEmpty ? 'Condição sistêmica (${_humanizeFieldKey(k.toString())}): Sim' : 'Condição sistêmica (${_humanizeFieldKey(k.toString())}): Sim ($detalhe)');
          }
        });
      }

      // Inclui todos os demais campos preenchidos da anamnese unificada (medicamentos, hábitos, história familiar/dental, etc.)
      final remainingAnamnese = Map<String, dynamic>.from(anamnese)
        ..remove('queixaPrincipal')
        ..remove('hda')
        ..remove('historiaDoencaAtual')
        ..remove('sistemico')
        ..remove('paciente');
      anamneseLines.addAll(_extractFilledSheetLines(remainingAnamnese));
    }

    final bpLines = <String>[];
    final rawBpEntries = bloodPressure?['entries'];
    if (rawBpEntries is List) {
      for (final item in rawBpEntries) {
        if (item is! Map) continue;
        final date = (item['date'] ?? item['data'] ?? '').toString().trim();
        final time = (item['time'] ?? item['hora'] ?? '').toString().trim();
        final val = (item['pressure'] ?? item['valor'] ?? '').toString().trim();
        if (date.isEmpty && time.isEmpty && val.isEmpty) continue;
        final when = [date, time].where((s) => s.isNotEmpty).join(' às ');
        bpLines.add(when.isEmpty ? 'P.A.: $val mmHg' : '$when — P.A.: $val mmHg');
      }
    }

    final odontogramNoteLines = <String>[];
    if (odontogramNotes != null && odontogramNotes.isNotEmpty) {
      const labels = <String, String>{
        'dentesExtruidos': 'Dentes extruídos',
        'abfracoes': 'Abfrações',
        'facetasDesgaste': 'Facetas de desgaste',
        'diastemas': 'Diastemas',
        'fraturasTraumas': 'Fraturas (Traumas)',
        'mobilidade': 'Mobilidade',
        'apinhamento': 'Apinhamento',
      };
      labels.forEach((key, label) {
        final val = (odontogramNotes[key] ?? '').toString().trim();
        if (val.isNotEmpty) odontogramNoteLines.add('$label: $val');
      });
    }

    final specialtyEntries = <(String, Map<String, dynamic>?)>[
      ('Exame Extraoral', extraoral),
      ('Exame Intraoral', intraoral),
      ('Exame Oclusal', oclusal),
      ('DTM', dtm),
      ('PPR', ppr),
      ('Endodontia', endodontia),
      ('Periograma', periograma),
      ('Odontopediatria', odontopediatria),
      ('Encaminhamentos Internos', encaminhamentos),
    ];

    final tcleSignatureWidget = tcle != null ? _buildSignatureWidget(tcle['strokes']) : null;

    doc.addPage(
      pw.MultiPage(
        maxPages: 200,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          _header(
            'Prontuário Odontológico Completo',
            patient.fullName,
            subtitle: 'Código do Prontuário: ${patient.displayProntuarioCode}'
                '${patient.registrationOrder != null && patient.registrationOrder! > 0 ? "  •  Cadastro #${patient.registrationOrder}" : ""}'
                '  •  Documento compilado conforme LGPD',
          ),
          pw.SizedBox(height: 8),
          if (patient.socialName != null && patient.socialName!.trim().isNotEmpty)
            pw.Text('Nome Social: ${patient.socialName!.trim()}', style: const pw.TextStyle(fontSize: 9)),
          if (patient.isPiiRedacted)
            pw.Text(
              'Código do Prontuário: ${patient.displayProntuarioCode}  |  Dados pessoais protegidos (LGPD)',
              style: const pw.TextStyle(fontSize: 9),
            )
          else ...[
            pw.Text('Código do Prontuário: ${patient.displayProntuarioCode}  |  CPF: ${patient.cpf}  |  Nascimento: ${_dateFmt.format(patient.birthDate)} ($age anos)  |  Sexo: ${patient.gender ?? "N/I"}', style: const pw.TextStyle(fontSize: 9)),
            if (patient.susNumber != null && patient.susNumber!.isNotEmpty)
              pw.Text('Cartão SUS: ${patient.susNumber}', style: const pw.TextStyle(fontSize: 9)),
            if ((patient.phone != null && patient.phone!.isNotEmpty) || (patient.email != null && patient.email!.isNotEmpty))
              pw.Text('Telefone: ${patient.phone ?? "-"}  |  E-mail: ${patient.email ?? "-"}', style: const pw.TextStyle(fontSize: 9)),
            if (formattedAddress.isNotEmpty)
              pw.Text('Endereço: $formattedAddress', style: const pw.TextStyle(fontSize: 9)),
          ],
          pw.SizedBox(height: 12),

          pw.Text('0. ANAMNESE', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          if (anamneseLines.isEmpty)
            pw.Text('Nenhuma anamnese registrada.', style: const pw.TextStyle(fontSize: 9))
          else
            ...anamneseLines.map((line) => pw.Text('• $line', style: const pw.TextStyle(fontSize: 9))),
          pw.SizedBox(height: 12),

          if (bpLines.isNotEmpty) ...[
            pw.Text('HISTÓRICO DE PRESSÃO ARTERIAL (${bpLines.length})', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            ...bpLines.map((line) => pw.Text('• $line', style: const pw.TextStyle(fontSize: 9))),
            pw.SizedBox(height: 12),
          ],

          pw.Text('1. ODONTOGRAMA (${odontogram?.teeth.length ?? 0} registros)', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          if ((odontogram == null || odontogram.teeth.isEmpty) && odontogramNoteLines.isEmpty)
            pw.Text('Nenhum registro no odontograma.', style: const pw.TextStyle(fontSize: 9))
          else ...[
            if (odontogram != null && odontogram.teeth.isNotEmpty)
              ...odontogram.teeth.map((t) => pw.Text(
                    '• Dente ${t.toothNumber}: ${t.condition.name} (${t.surfaces.map((s) => s.name).join(", ")}) ${t.observation ?? ""}',
                    style: const pw.TextStyle(fontSize: 9),
                  )),
            if (odontogramNoteLines.isNotEmpty) ...[
              pw.SizedBox(height: 4),
              ...odontogramNoteLines.map((line) => pw.Text('• $line', style: const pw.TextStyle(fontSize: 9))),
            ],
          ],
          pw.SizedBox(height: 12),

          pw.Text('2. PLANO DE TRATAMENTO (${plans.length})', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          if (plans.isEmpty)
            pw.Text('Nenhum plano de tratamento registrado.', style: const pw.TextStyle(fontSize: 9))
          else
            for (int pIdx = 0; pIdx < plans.length; pIdx++) ...[
              if (plans.length > 1)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 4, bottom: 2),
                  child: pw.Text(
                    'Plano ${pIdx + 1} (${plans[pIdx].status.name.toUpperCase()} • ${_dateFmt.format(plans[pIdx].createdAt.toLocal())}): ${plans[pIdx].description}',
                    style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
                  ),
                ),
              ...plans[pIdx].items.map((item) => pw.Text(
                    '• ${item.procedureName}${item.toothNumber != null ? " (Dente ${item.toothNumber})" : ""} — ${item.status.name.toUpperCase()}${item.observation != null && item.observation!.trim().isNotEmpty ? " (${item.observation!.trim()})" : ""}',
                    style: const pw.TextStyle(fontSize: 9),
                  )),
            ],
          pw.SizedBox(height: 12),

          pw.Text('3. EVOLUÇÕES CLÍNICAS (${evolutions.length})', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          if (evolutions.isEmpty)
            pw.Text('Nenhuma evolução registrada.', style: const pw.TextStyle(fontSize: 9))
          else
            ...evolutions.map((e) => pw.Container(
                  margin: const pw.EdgeInsets.only(bottom: 6),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        '${_dateTimeFmt.format(e.createdAt.toLocal())} • ${e.clinicName ?? "Clínica"} • Dupla: ${e.studentName ?? "N/I"} • ${e.isSignedByProfessor ? "ASSINADO" : "PENDENTE"}',
                        style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
                      ),
                      pw.Text(e.displayDescription, style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                )),
          pw.SizedBox(height: 12),

          pw.Text('4. RECEITAS (${prescriptions.length}) E ATESTADOS (${certificates.length})', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          ...prescriptions.map((r) => pw.Text(
                '• Receita (${_dateFmt.format(r.createdAt.toLocal())}): ${r.items.map((i) => "${i.medicineName} ${i.dosage}").join("; ")}',
                style: const pw.TextStyle(fontSize: 9),
              )),
          ...certificates.map((c) => pw.Text(
                '• Atestado (${_dateFmt.format(c.createdAt.toLocal())}): ${c.daysOfRest} dia(s)${c.cid != null && c.cid!.isNotEmpty ? " • CID ${c.cid}" : ""}',
                style: const pw.TextStyle(fontSize: 9),
              )),
          pw.SizedBox(height: 12),

          pw.Text('5. EXAMES E FICHAS DE ESPECIALIDADES', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          ...specialtyEntries.expand((entry) {
            final details = _extractFilledSheetLines(entry.$2);
            final hasPprDrawing = entry.$1 == 'PPR' &&
                entry.$2 != null &&
                entry.$2!['desenhoArcada'] is List &&
                (entry.$2!['desenhoArcada'] as List).isNotEmpty;
            if (details.isEmpty && !hasPprDrawing) {
              return [
                pw.Text('• ${entry.$1}: Sem registro', style: const pw.TextStyle(fontSize: 9)),
              ];
            }
            return [
              pw.SizedBox(height: 4),
              pw.Text(
                '${entry.$1} (${details.length} registro(s)):',
                style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold),
              ),
              ...details.map(
                (line) => pw.Padding(
                  padding: const pw.EdgeInsets.only(left: 10, top: 1),
                  child: pw.Text('- $line', style: const pw.TextStyle(fontSize: 8.5)),
                ),
              ),
              if (hasPprDrawing) ...[
                pw.SizedBox(height: 6),
                pw.Center(child: _buildPprArchDiagramWidget(entry.$2!['desenhoArcada'])),
              ],
            ];
          }),
          pw.SizedBox(height: 12),

          pw.Text('6. TCLE / CONSENTIMENTO LGPD', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.Text(
            tcle != null && tcle['accepted'] == true
                ? 'Termo assinado/aceito em ${tcle["acceptedAt"] ?? "data registrada"}.'
                : 'Termo pendente de assinatura.',
            style: const pw.TextStyle(fontSize: 9),
          ),
          if (tcleSignatureWidget != null) ...[
            pw.SizedBox(height: 8),
            tcleSignatureWidget,
          ],
        ],
      ),
    );
    return _saveDocument(doc, 'prontuario_completo', patient.fullName);
  }

  /// Gera guia em PDF de Encaminhamento Interno entre Clínicas da Clínica Escola.
  static Future<File> generateReferralGuidePdf({
    required Patient patient,
    required String originClinic,
    required String destinationClinic,
    required String specialty,
    required String priority,
    required String reason,
    String? toothOrRegion,
    required String requestedBy,
  }) async {
    final doc = await PdfFontHelper.createDocument();
    final nowStr = _dateTimeFmt.format(DateTime.now());
    final age = SafeDateParser.calculateAge(patient.birthDate);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (_) => pw.Column(
          mainAxisSize: pw.MainAxisSize.min,
          children: [
            pw.Divider(color: PdfColors.grey400),
            pw.SizedBox(height: 8),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('Solicitante: $requestedBy', style: const pw.TextStyle(fontSize: 9.5)),
                    pw.Text('Inserido automaticamente na Fila de Espera da clínica destino.', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('_______________________________', style: const pw.TextStyle(fontSize: 9)),
                    pw.Text('Assinatura / Carimbo Docente', style: const pw.TextStyle(fontSize: 8.5)),
                  ],
                ),
              ],
            ),
          ],
        ),
        build: (_) => [
          _header(
            'Guia de Encaminhamento Interno',
            patient.fullName,
            subtitle: 'Prontuário ${patient.displayProntuarioCode} • Clínica Escola Odontológica • Emitido em $nowStr',
          ),
          pw.SizedBox(height: 16),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('DADOS DO PACIENTE', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 6),
                pw.Text('Nome: ${patient.fullName}  |  Prontuário: ${patient.displayProntuarioCode}', style: const pw.TextStyle(fontSize: 10)),
                if (patient.isPiiRedacted)
                  pw.Text(
                    'Dados pessoais protegidos (LGPD)',
                    style: const pw.TextStyle(fontSize: 9.5),
                  )
                else
                  pw.Text(
                    'CPF: ${patient.cpf.isEmpty ? "N/I" : patient.cpf}  |  Idade: $age anos  |  Telefone: ${patient.phone ?? "N/I"}',
                    style: const pw.TextStyle(fontSize: 9.5),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: 16),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              color: PdfColors.teal50,
              border: pw.Border.all(color: PdfColors.teal300),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('DADOS DO ENCAMINHAMENTO', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 8),
                pw.Text('Clínica de Origem: $originClinic', style: const pw.TextStyle(fontSize: 10)),
                pw.Text('Clínica de Destino: $destinationClinic', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                pw.Text('Especialidade: $specialty  |  Prioridade: $priority', style: const pw.TextStyle(fontSize: 10)),
                if (toothOrRegion != null && toothOrRegion.trim().isNotEmpty)
                  pw.Text('Dente / Região: ${toothOrRegion.trim()}', style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
          ),
          pw.SizedBox(height: 16),
          pw.Text('MOTIVO CLÍNICO / CONDUTA SOLICITADA', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          ...reason
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .map(
                (paragraph) => pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 6),
                  child: pw.Text(paragraph, style: const pw.TextStyle(fontSize: 10, lineSpacing: 2.2)),
                ),
              ),
        ],
      ),
    );

    return _saveDocument(doc, 'guia_encaminhamento', patient.fullName);
  }
}
