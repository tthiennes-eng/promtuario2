import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../viewmodels/attachment_viewmodel.dart';
import '../viewmodels/prontuario_summary_provider.dart';
import '../../domain/entities/attachment.dart';

class ExamsScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const ExamsScreen({super.key, required this.patientId, required this.patientName});

  /// Gera nome temporário sanitizado e único por anexo (evita colisão/lock de escrita no Windows
  /// quando dois pacientes têm arquivos com o mesmo nome, ex.: IM00001.dcm).
  static String buildTempAttachmentFileName(Attachment attachment) {
    final rawExt = attachment.fileExtension.trim().toLowerCase();
    final ext = RegExp(r'^[a-z0-9]{1,10}$').hasMatch(rawExt) ? rawExt : 'bin';
    final safeId = attachment.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final idSuffix = safeId.isEmpty
        ? 'tmp'
        : safeId.substring(0, safeId.length > 8 ? 8 : safeId.length);
    var rawBase = (attachment.description?.trim().isNotEmpty ?? false)
        ? attachment.description!.trim()
        : 'anexo';
    if (rawBase.toLowerCase().endsWith('.$ext')) {
      rawBase = rawBase.substring(0, rawBase.length - ext.length - 1);
    }
    final safeBase = rawBase
        .replaceAll(RegExp(r'[^\w\-]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final effectiveBase = safeBase.isEmpty ? 'anexo' : safeBase;
    return '${effectiveBase}_$idSuffix.$ext';
  }

  @override
  ConsumerState<ExamsScreen> createState() => _ExamsScreenState();
}

class _ExamsScreenState extends ConsumerState<ExamsScreen> {
  final ImagePicker _picker = ImagePicker();
  bool _isUploading = false;
  String _filter = 'all'; // all, images, texts

  static const _maxAttachmentSizeBytes = 20 * 1024 * 1024; // 20 MB

  static const _allowedImageExtensions = [
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic',
  ];

  static const _allowedDicomExtensions = [
    'dcm', 'dicom',
  ];

  static const _allowedTextAndDocExtensions = [
    'txt', 'md', 'csv', 'json', 'xml', 'log', 'rtf',
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'tif', 'tiff',
  ];

  String _typeLabel(AttachmentType type) {
    return switch (type) {
      AttachmentType.xRay => 'Radiografia',
      AttachmentType.image => 'Foto Clínica',
      AttachmentType.document => 'Texto / Laudo',
      AttachmentType.video => 'Vídeo',
      AttachmentType.other => 'Outro',
    };
  }

  final Map<String, Future<Response<List<int>>>> _imageFutureCache = {};

  Widget _buildAuthenticatedRemoteImage(String remoteUrl, {required BoxFit fit, double errorIconSize = 32}) {
    final dio = ref.read(apiClientProvider).instance;
    final future = _imageFutureCache.putIfAbsent(
      remoteUrl,
      () => dio
          .get<List<int>>(remoteUrl, options: Options(responseType: ResponseType.bytes))
          .catchError((Object err, StackTrace st) {
            _imageFutureCache.remove(remoteUrl);
            Error.throwWithStackTrace(err, st);
          }),
    );
    return FutureBuilder<Response<List<int>>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final bytes = snapshot.data?.data;
        if (snapshot.hasError || bytes == null || bytes.isEmpty) {
          return Center(child: Icon(Icons.broken_image, color: Colors.grey, size: errorIconSize));
        }
        return Image.memory(
          Uint8List.fromList(bytes),
          fit: fit,
          errorBuilder: (_, __, ___) => Center(child: Icon(Icons.broken_image, color: Colors.grey, size: errorIconSize)),
        );
      },
    );
  }

  Widget _buildCardPreview(Attachment attachment) {
    if (attachment.isImageFile) {
      final localPath = attachment.localPath;
      if (!kIsWeb && localPath != null && localPath.isNotEmpty && File(localPath).existsSync()) {
        return Image.file(
          File(localPath),
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, color: Colors.grey)),
        );
      }
      final remoteUrl = attachment.remoteUrl;
      if (remoteUrl != null && remoteUrl.isNotEmpty) {
        return _buildAuthenticatedRemoteImage(remoteUrl, fit: BoxFit.cover);
      }
    }

    final ext = attachment.fileExtension.isEmpty
        ? (attachment.isTextFile ? 'TXT' : 'DOC')
        : attachment.fileExtension.toUpperCase();
    final isDicom = attachment.isDicomFile;
    final isText = attachment.isTextFile;
    final cs = Theme.of(context).colorScheme;
    final fgColor = isDicom
        ? const Color(0xFF006494)
        : (isText ? cs.primary : Colors.amber.shade700);
    final bgColor = fgColor.withValues(alpha: 0.12);
    final icon = isDicom
        ? Icons.view_in_ar_outlined
        : (isText ? Icons.description_outlined : Icons.picture_as_pdf_outlined);

    return Container(
      color: bgColor,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 42, color: fgColor),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: fgColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              ext,
              style: TextStyle(color: fgColor, fontWeight: FontWeight.bold, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFullImage(Attachment attachment) {
    final localPath = attachment.localPath;
    if (!kIsWeb && localPath != null && localPath.isNotEmpty && File(localPath).existsSync()) {
      return Image.file(
        File(localPath),
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, size: 64)),
      );
    }
    final remoteUrl = attachment.remoteUrl;
    if (remoteUrl != null && remoteUrl.isNotEmpty) {
      return _buildAuthenticatedRemoteImage(remoteUrl, fit: BoxFit.contain, errorIconSize: 64);
    }
    return const Center(child: Icon(Icons.broken_image, size: 64));
  }

  Future<String> _loadTextContent(Attachment attachment) async {
    final localPath = attachment.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      final file = File(localPath);
      if (await file.exists()) {
        return file.readAsString();
      }
    }
    final remoteUrl = attachment.remoteUrl;
    if (remoteUrl != null && remoteUrl.isNotEmpty) {
      final response = await ref.read(apiClientProvider).instance.get<String>(
        remoteUrl,
        options: Options(responseType: ResponseType.plain),
      );
      return response.data ?? '';
    }
    return 'Conteúdo do arquivo não disponível.';
  }

  String? _resolveMimeType(String extension) {
    return switch (extension.trim().toLowerCase()) {
      'dcm' || 'dicom' => 'application/dicom',
      'pdf' => 'application/pdf',
      'txt' || 'md' || 'csv' || 'log' => 'text/plain',
      'json' => 'application/json',
      'xml' => 'application/xml',
      'rtf' => 'application/rtf',
      'doc' => 'application/msword',
      'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'xls' => 'application/vnd.ms-excel',
      'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'tif' || 'tiff' => 'image/tiff',
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      _ => null,
    };
  }

  Future<void> _openExternally(Attachment attachment) async {
    if (kIsWeb) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Abertura externa de arquivos locais não está disponível no navegador.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    String target = '';
    if (attachment.localPath != null &&
        attachment.localPath!.isNotEmpty &&
        File(attachment.localPath!).existsSync()) {
      target = attachment.localPath!;
    } else if (attachment.remoteUrl != null && attachment.remoteUrl!.isNotEmpty) {
      try {
        final response = await ref.read(apiClientProvider).instance.get<List<int>>(
          attachment.remoteUrl!,
          options: Options(responseType: ResponseType.bytes),
        );
        final bytes = response.data;
        if (bytes != null && bytes.isNotEmpty) {
          final tempDir = await getTemporaryDirectory();
          final Directory targetDir;
          if (!OfflinePolicy.isOfflineModeEnabled) {
            targetDir = Directory(p.join(tempDir.path, 'sigodonto_mobile_preview'));
            if (!await targetDir.exists()) {
              await targetDir.create(recursive: true);
            }
          } else {
            targetDir = tempDir;
          }
          final safeName = ExamsScreen.buildTempAttachmentFileName(attachment);
          final file = File(p.join(targetDir.path, safeName));
          await file.writeAsBytes(bytes, flush: true);
          target = file.path;
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Erro ao baixar anexo autenticado: $e'), backgroundColor: Colors.red),
          );
        }
        return;
      }
    }
    if (target.isEmpty) return;

    final file = File(target);
    if (!await file.exists()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Arquivo local não encontrado.'), backgroundColor: Colors.red),
        );
      }
      return;
    }
    final resolvedPath = p.normalize(file.absolute.path);

    try {
      if (Platform.isWindows) {
        // CRIT-09: Nunca invoca cmd.exe (/c start) para evitar injeção de comando via metacaracteres no caminho.
        await Process.run('explorer.exe', [resolvedPath], runInShell: false);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [resolvedPath], runInShell: false);
      } else if (Platform.isMacOS) {
        await Process.run('open', [resolvedPath], runInShell: false);
      } else if (Platform.isAndroid || Platform.isIOS) {
        final mimeType = _resolveMimeType(attachment.fileExtension);
        var result = await OpenFilex.open(resolvedPath, type: mimeType);
        if (result.type == ResultType.noAppToOpen && mimeType != null) {
          // Alguns visualizadores DICOM/documentos no Android registram */* em vez do MIME específico.
          result = await OpenFilex.open(resolvedPath, type: '*/*');
        }
        if (result.type != ResultType.done && mounted) {
          final message = switch (result.type) {
            ResultType.noAppToOpen => attachment.isDicomFile
                ? 'Nenhum visualizador DICOM encontrado neste aparelho. Instale um visualizador DICOM na loja de aplicativos.'
                : 'Nenhum aplicativo instalado conseguiu abrir este arquivo (${attachment.fileExtension.toUpperCase()}).',
            ResultType.permissionDenied => 'Permissão negada para abrir o arquivo externamente.',
            ResultType.fileNotFound => 'Arquivo local não encontrado.',
            _ => 'Não foi possível abrir o arquivo: ${result.message}',
          };
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(message), backgroundColor: Colors.orange.shade800),
          );
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Arquivo salvo em: $resolvedPath')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não foi possível abrir o arquivo: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final attachmentsAsync = ref.watch(attachmentViewModelProvider(widget.patientId));
    final userRole = ref.watch(authViewModelProvider).user?.role;
    final canManageDocs = userRole?.canManageProntuarioDocuments ?? false;
    final isAdminOnly = userRole?.isAdministrativeOnly ?? false;
    final effectiveFilter = (isAdminOnly && _filter == 'images') ? 'all' : _filter;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(isAdminOnly ? 'Documentos Administrativos' : 'Exames & Fotos'),
            Text(widget.patientName, style: const TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() => _imageFutureCache.clear());
              ref.invalidate(attachmentViewModelProvider(widget.patientId));
            },
          ),
        ],
      ),
      floatingActionButton: canManageDocs && !attachmentsAsync.hasError
          ? FloatingActionButton.extended(
              onPressed: _isUploading ? null : _showUploadOptions,
              label: Text(
                _isUploading
                    ? 'Enviando...'
                    : (isAdminOnly ? 'Anexar Documento' : 'Anexar Exame / Arquivo'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              icon: _isUploading
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.upload_file),
            )
          : null,
      body: Column(
        children: [
          if (!canManageDocs)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.amber.shade700.withValues(alpha: 0.14),
                border: Border(
                  bottom: BorderSide(color: Colors.amber.shade700.withValues(alpha: 0.45)),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 18, color: Colors.amber.shade700),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Modo somente leitura (Aluno): você pode visualizar e abrir os exames e fotos abaixo.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (isAdminOnly)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.45),
                border: Border(
                  bottom: BorderSide(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.description_outlined, size: 18, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Perfil administrativo: visualize e anexe documentos administrativos (TCLE, Encaminhamento ou Documento Administrativo). Exames clínicos e imagens DICOM são restritos à equipe clínica.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Todos'),
                  selected: effectiveFilter == 'all',
                  onSelected: (_) => setState(() => _filter = 'all'),
                ),
                if (!isAdminOnly)
                  ChoiceChip(
                    label: const Text('Imagens, Radiografias & DICOM'),
                    selected: effectiveFilter == 'images',
                    onSelected: (_) => setState(() => _filter = 'images'),
                  ),
                ChoiceChip(
                  label: const Text('Arquivos de Texto & Documentos'),
                  selected: effectiveFilter == 'texts',
                  onSelected: (_) => setState(() => _filter = 'texts'),
                ),
              ],
            ),
          ),
          Expanded(
            child: attachmentsAsync.when(
              data: (attachments) {
                final filtered = attachments.where((a) {
                  if (effectiveFilter == 'images') return a.isImageFile || a.isDicomFile;
                  if (effectiveFilter == 'texts') return a.isTextFile || a.isDocumentFile || (!a.isImageFile && !a.isDicomFile);
                  return true;
                }).toList();

                if (filtered.isEmpty) {
                  return Center(
                    child: Text(
                      isAdminOnly
                          ? 'Nenhum documento administrativo anexado.'
                          : 'Nenhuma imagem, radiografia ou arquivo de texto anexado.',
                      style: const TextStyle(color: Colors.grey),
                    ),
                  );
                }

                return GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: MediaQuery.of(context).size.width > 900 ? 4 : 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.85,
                  ),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) => _buildAttachmentCard(filtered[index]),
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(attachmentViewModelProvider(widget.patientId))),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentCard(Attachment attachment) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showAttachmentFullScreen(attachment),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildCardPreview(attachment),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: attachment.isSynced ? Colors.green.shade700 : Colors.orange.shade700,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        attachment.isSynced ? 'Nuvem' : 'Local',
                        style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _typeLabel(attachment.type).toUpperCase(),
                    style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Color(0xFF006494)),
                  ),
                  Text(
                    attachment.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    DateFormat('dd/MM/yyyy').format(attachment.date),
                    style: const TextStyle(fontSize: 10, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showUploadOptions() {
    final isAdminOnly =
        ref.read(authViewModelProvider).user?.role.isAdministrativeOnly ?? false;
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: isAdminOnly
              ? [
                  ListTile(
                    leading: const Icon(Icons.description_outlined, color: Color(0xFF006494)),
                    title: const Text('Selecionar Documento Administrativo'),
                    subtitle: const Text('PDF, DOC, DOCX, XLS, XLSX, TXT, MD, CSV, RTF'),
                    onTap: () {
                      Navigator.pop(context);
                      _handleAdministrativeDocumentPick();
                    },
                  ),
                ]
              : [
                  ListTile(
                    leading: const Icon(Icons.photo_library_outlined, color: Color(0xFF006494)),
                    title: const Text('Selecionar Imagem / Radiografia'),
                    subtitle: const Text('JPG, PNG, WEBP, BMP, GIF, HEIC'),
                    onTap: () {
                      Navigator.pop(context);
                      _handleFilePick(imagesOnly: true);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.view_in_ar_outlined, color: Color(0xFF006494)),
                    title: const Text('Selecionar Exame DICOM (Tomografia / RX)'),
                    subtitle: const Text('DCM, DICOM • até 20 MB por arquivo'),
                    onTap: () {
                      Navigator.pop(context);
                      _handleDicomPick();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.description_outlined, color: Color(0xFF006494)),
                    title: const Text('Selecionar Arquivo de Texto / Laudo'),
                    subtitle: const Text('TXT, MD, CSV, JSON, XML, PDF, DOC, DOCX, XLS, XLSX, TIF'),
                    onTap: () {
                      Navigator.pop(context);
                      _handleFilePick(imagesOnly: false);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.note_add_outlined, color: Color(0xFF006494)),
                    title: const Text('Escrever Laudo / Texto (.txt)'),
                    subtitle: const Text('Criar e anexar um arquivo de texto diretamente no app'),
                    onTap: () {
                      Navigator.pop(context);
                      _showCreateTextAttachmentDialog();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.camera_alt_outlined, color: Colors.blueGrey),
                    title: const Text('Tirar Foto Clínica (Câmera)'),
                    onTap: () {
                      Navigator.pop(context);
                      _handleCameraUpload();
                    },
                  ),
                ],
        ),
      ),
    );
  }

  Future<void> _handleAdministrativeDocumentPick() async {
    const allowedAdminDocExtensions = [
      'pdf', 'doc', 'docx', 'xls', 'xlsx', 'txt', 'md', 'csv', 'rtf',
    ];
    FilePickerResult? result;
    try {
      result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: allowedAdminDocExtensions,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível abrir o seletor de arquivos: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    if (result == null || result.files.isEmpty) return;
    try {
      final path = result.files.first.path;
      if (path == null || path.isEmpty) return;

      final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
      if (_allowedDicomExtensions.contains(ext)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Arquivos DICOM são restritos à equipe clínica.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      final file = File(path);
      if (!await _validateFileSize(file)) return;

      final selectedApiType = await _selectAdministrativeApiType();
      if (selectedApiType != null && mounted) {
        await _uploadFile(
          file,
          AttachmentType.document,
          description: p.basename(path),
          apiType: selectedApiType,
        );
      }
    } finally {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (_) {}
      }
    }
  }

  Future<String?> _selectAdministrativeApiType() async {
    const options = [
      'Documento Administrativo',
      'TCLE',
      'Encaminhamento',
    ];
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Tipo de Documento Administrativo'),
        children: options.map((label) {
          return SimpleDialogOption(
            onPressed: () => Navigator.pop(context, label),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: label == 'Documento Administrativo'
                      ? FontWeight.bold
                      : FontWeight.normal,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Future<bool> _validateFileSize(File file) async {
    final int length;
    try {
      length = await file.length();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível acessar o arquivo selecionado: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
    if (length == 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Arquivo vazio não pode ser anexado.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
    if (length > _maxAttachmentSizeBytes) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Arquivo muito grande. O tamanho máximo permitido por anexo é 20 MB.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
    return true;
  }

  Future<void> _handleDicomPick() async {
    // No Android/iOS, o MIME de .dcm/.dicom frequentemente não está registrado no sistema,
    // o que faz FileType.custom ocultar esses arquivos; usamos FileType.any no mobile
    // e validamos a extensão explicitamente logo após a seleção.
    final useAnyType = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    FilePickerResult? result;
    try {
      result = await FilePicker.pickFiles(
        type: useAnyType ? FileType.any : FileType.custom,
        allowedExtensions: useAnyType ? null : _allowedDicomExtensions,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível abrir o seletor de arquivos: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    if (result == null || result.files.isEmpty) return;
    try {
      final path = result.files.first.path;
      if (path == null || path.isEmpty) return;

      final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
      if (!_allowedDicomExtensions.contains(ext)) {
        if (mounted) {
          final msg = ext == 'zip'
              ? 'Arquivos .zip não são aceitos diretamente. Extraia o ZIP e selecione um arquivo .dcm ou .dicom individual.'
              : 'Selecione um arquivo DICOM válido (.dcm ou .dicom).';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(msg), backgroundColor: Colors.orange.shade800),
          );
        }
        return;
      }

      final file = File(path);
      if (!await _validateFileSize(file)) return;

      if (mounted) {
        await _uploadFile(file, AttachmentType.xRay, description: p.basename(path));
      }
    } finally {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleFilePick({required bool imagesOnly}) async {
    FilePickerResult? result;
    try {
      result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: imagesOnly ? _allowedImageExtensions : _allowedTextAndDocExtensions,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível abrir o seletor de arquivos: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    if (result == null || result.files.isEmpty) return;
    try {
      final path = result.files.first.path;
      if (path == null || path.isEmpty) return;

      final file = File(path);
      if (!await _validateFileSize(file)) return;

      final defaultType = imagesOnly ? AttachmentType.image : AttachmentType.document;
      final type = imagesOnly ? await _selectAttachmentType(initial: defaultType) : AttachmentType.document;
      if (type != null && mounted) {
        await _uploadFile(file, type, description: p.basename(path));
      }
    } finally {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleCameraUpload() async {
    XFile? photo;
    try {
      photo = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 80,
        maxWidth: 1920,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível acessar a câmera: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }
    if (photo == null) return;
    final file = File(photo.path);
    try {
      if (!await _validateFileSize(file)) return;
      final type = await _selectAttachmentType(initial: AttachmentType.image);
      if (type != null && mounted) {
        await _uploadFile(file, type, description: p.basename(photo.path));
      }
    } finally {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        try {
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _showCreateTextAttachmentDialog() async {
    final result = await showDialog<({String title, String body})>(
      context: context,
      builder: (_) => const _CreateTextAttachmentDialog(),
    );
    if (result == null || result.body.isEmpty) return;

    final safeTitle = (result.title.isEmpty ? 'laudo_exame' : result.title)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final isOfflineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final Directory targetDir;
    if (isOfflineAllowed) {
      final dir = await getApplicationDocumentsDirectory();
      targetDir = Directory(p.join(dir.path, 'SIGOdonto_Anexos'));
    } else {
      final tempDir = await getTemporaryDirectory();
      targetDir = Directory(p.join(tempDir.path, 'sigodonto_mobile_upload'));
    }
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final fileName = '${safeTitle.isEmpty ? "laudo" : safeTitle}_$stamp.txt';
    final file = File(p.join(targetDir.path, fileName));
    await file.writeAsString(result.body);

    try {
      if (mounted) {
        await _uploadFile(
          file,
          AttachmentType.document,
          description: result.title.isEmpty ? fileName : '${result.title}.txt',
        );
      }
    } finally {
      if (!isOfflineAllowed) {
        try {
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _uploadFile(
    File file,
    AttachmentType type, {
    String? description,
    String? apiType,
  }) async {
    setState(() => _isUploading = true);
    try {
      await ref
          .read(attachmentViewModelProvider(widget.patientId).notifier)
          .uploadFile(file, type, description: description, apiType: apiType);
      if (!mounted) return;
      ref.invalidate(prontuarioSummaryProvider(widget.patientId));
      ref.invalidate(clinicalTimelineProvider(widget.patientId));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Arquivo anexado com sucesso!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao anexar arquivo: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<AttachmentType?> _selectAttachmentType({AttachmentType? initial}) async {
    return showDialog<AttachmentType>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Categoria do Anexo'),
        children: [
          AttachmentType.xRay,
          AttachmentType.image,
          AttachmentType.document,
          AttachmentType.other,
        ].map((type) {
          return SimpleDialogOption(
            onPressed: () => Navigator.pop(context, type),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                _typeLabel(type),
                style: TextStyle(
                  fontWeight: type == initial ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  void _showAttachmentFullScreen(Attachment attachment) {
    final Future<String>? textFuture =
        attachment.isTextFile ? _loadTextContent(attachment) : null;
    showDialog(
      context: context,
      builder: (dialogContext) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text('${attachment.name} • ${DateFormat('dd/MM/yyyy').format(attachment.date.toLocal())}'),
            actions: [
              if (!attachment.isImageFile)
                IconButton(
                  icon: const Icon(Icons.open_in_new),
                  tooltip: 'Abrir arquivo externamente',
                  onPressed: () => _openExternally(attachment),
                ),
              if (ref.read(authViewModelProvider).user?.role == UserRole.admin ||
                  ref.read(authViewModelProvider).user?.role == UserRole.coordenador ||
                  ref.read(authViewModelProvider).user?.role == UserRole.professor)
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () async {
                    try {
                      await ref
                          .read(attachmentViewModelProvider(widget.patientId).notifier)
                          .removeAttachment(attachment.id);
                      if (mounted) {
                        ref.invalidate(prontuarioSummaryProvider(widget.patientId));
                        ref.invalidate(clinicalTimelineProvider(widget.patientId));
                      }
                      if (dialogContext.mounted) Navigator.pop(dialogContext);
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Erro ao excluir anexo: $e'), backgroundColor: Colors.red),
                        );
                      }
                    }
                  },
                ),
            ],
          ),
          body: attachment.isImageFile
              ? InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5.0,
                  child: Center(child: _buildFullImage(attachment)),
                )
              : attachment.isTextFile
                  ? FutureBuilder<String>(
                      future: textFuture,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState == ConnectionState.waiting) {
                          return const Center(child: CircularProgressIndicator());
                        }
                        if (snapshot.hasError) {
                          return Center(
                            child: Text('Não foi possível ler o arquivo de texto: ${snapshot.error}'),
                          );
                        }
                        return SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                            ),
                            child: SelectableText(
                              snapshot.data ?? '',
                              style: const TextStyle(fontSize: 14, height: 1.5),
                            ),
                          ),
                        );
                      },
                    )
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              attachment.isDicomFile
                                  ? Icons.view_in_ar_outlined
                                  : Icons.description_outlined,
                              size: 72,
                              color: attachment.isDicomFile
                                  ? const Color(0xFF006494)
                                  : Colors.amber.shade800,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              attachment.name,
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              attachment.isDicomFile
                                  ? 'Formato: DICOM (.${attachment.fileExtension.toUpperCase()}) • Exame Radiológico / Tomográfico'
                                  : 'Formato: ${attachment.fileExtension.toUpperCase()}',
                              style: const TextStyle(color: Colors.blueGrey),
                              textAlign: TextAlign.center,
                            ),
                            if (attachment.isDicomFile) ...[
                              const SizedBox(height: 8),
                              const Text(
                                'Para visualizar cortes e reconstruções, abra o arquivo no visualizador DICOM instalado no dispositivo (ex.: Weasis, MicroDicom ou RadiAnt).',
                                style: TextStyle(fontSize: 12.5, color: Colors.grey),
                                textAlign: TextAlign.center,
                              ),
                            ],
                            const SizedBox(height: 24),
                            FilledButton.icon(
                              onPressed: () => _openExternally(attachment),
                              icon: const Icon(Icons.open_in_new),
                              label: Text(
                                attachment.isDicomFile
                                    ? 'Abrir em Visualizador DICOM'
                                    : 'Abrir Documento',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
        ),
      ),
    );
  }
}

class _CreateTextAttachmentDialog extends StatefulWidget {
  const _CreateTextAttachmentDialog();

  @override
  State<_CreateTextAttachmentDialog> createState() => _CreateTextAttachmentDialogState();
}

class _CreateTextAttachmentDialogState extends State<_CreateTextAttachmentDialog> {
  final _titleController = TextEditingController();
  final _contentController = TextEditingController();

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Novo Arquivo de Texto / Laudo'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Título do Arquivo',
                  hintText: 'Ex.: Laudo Radiográfico - Dente 16',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _contentController,
                maxLines: 8,
                decoration: const InputDecoration(
                  labelText: 'Conteúdo do Texto / Laudo',
                  hintText: 'Digite aqui o laudo ou observações do exame...',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () {
            final body = _contentController.text.trim();
            if (body.isEmpty) return;
            Navigator.pop(
              context,
              (title: _titleController.text.trim(), body: body),
            );
          },
          child: const Text('Salvar e Anexar'),
        ),
      ],
    );
  }
}
