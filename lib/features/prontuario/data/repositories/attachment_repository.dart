import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/repositories/i_attachment_repository.dart';
import 'package:uuid/uuid.dart';

class AttachmentRepository implements IAttachmentRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final String? Function(String patientId)? _resolveResponsiblePair;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;
  final UserRole? Function()? _getCurrentRole;
  final _logger = Logger('AttachmentRepository');

  static const String stagingFolderName = 'pending_uploads';
  static const List<String> administrativeApiTypes = [
    'Documento Administrativo',
    'TCLE',
    'Encaminhamento',
  ];

  /// Retorna o diretório privado do aplicativo usado para cópias de anexos pendentes offline.
  static Future<Directory> resolveStagingDirectory() async {
    Directory baseDir;
    try {
      baseDir = await getApplicationSupportDirectory();
    } catch (_) {
      baseDir = Directory(p.join(Directory.systemTemp.path, 'sigodonto_support'));
    }
    final stagingDir = Directory(p.join(baseDir.path, stagingFolderName));
    if (!await stagingDir.exists()) {
      await stagingDir.create(recursive: true);
    }
    return stagingDir;
  }

  /// Verifica se [filePath] aponta estritamente para um arquivo dentro do diretório privado
  /// de staging do aplicativo (evita excluir arquivos originais do usuário ao descartar pendências).
  static Future<bool> isInsideStagingDir(String filePath) async {
    if (filePath.trim().isEmpty || _isRemotePath(filePath)) return false;
    try {
      final stagingDir = await resolveStagingDirectory();
      final canonicalRoot = p.canonicalize(stagingDir.path);
      final canonicalTarget = p.canonicalize(filePath);
      return p.isWithin(canonicalRoot, canonicalTarget);
    } catch (_) {
      return false;
    }
  }

  /// Exclui do disco um arquivo somente se ele estiver dentro do diretório privado `pending_uploads`.
  static Future<void> deleteStagedFileIfOwned(String? filePath) async {
    if (filePath == null || filePath.trim().isEmpty) return;
    if (!await isInsideStagingDir(filePath)) return;
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static const Set<String> _knownExtensions = {
    '.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic',
    '.txt', '.md', '.csv', '.json', '.xml', '.log', '.rtf',
    '.pdf', '.doc', '.docx', '.xls', '.xlsx', '.dcm', '.dicom', '.tif', '.tiff',
  };

  static bool _isRemotePath(String? path) {
    if (path == null) return false;
    final normalized = path.trim().toLowerCase();
    return normalized.startsWith('http://') ||
        normalized.startsWith('https://') ||
        normalized.startsWith('/uploads') ||
        normalized.startsWith('/anexos/') ||
        normalized.startsWith('/api/anexos/');
  }

  AttachmentRepository(
    this._apiClient,
    this._localDb, [
    this._resolveResponsiblePair,
    this._canUseUnsyncedLocalFn,
    this._getCurrentRole,
  ]);

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final fn = _canUseUnsyncedLocalFn;
    if (fn == null) return true;
    return await fn();
  }

  String? _resolvedPair(String patientId) {
    final pair = _resolveResponsiblePair?.call(patientId)?.trim();
    return (pair != null && pair.isNotEmpty) ? pair : null;
  }

  Options? _pairOptions(String patientId) {
    final pair = _resolvedPair(patientId);
    if (pair == null) return null;
    return Options(headers: {'X-Responsible-Pair': Uri.encodeComponent(pair)});
  }

  String _resolveAuthenticatedFileUrl(String id, String? rawUrl) {
    final base = _apiClient.instance.options.baseUrl.replaceAll(RegExp(r'/+$'), '');
    if (id.isNotEmpty) {
      return '$base/Anexos/$id/file';
    }
    return _resolveRemoteUrl(rawUrl);
  }

  String _resolveRemoteUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) return '';
    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final base = _apiClient.instance.options.baseUrl;
    final uri = Uri.tryParse(base);
    if (uri == null) return trimmed;
    final origin = '${uri.scheme}://${uri.authority}';
    final normalizedPath = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return '$origin$normalizedPath';
  }

  String _typeToApiLabel(AttachmentType type, {String? apiType}) {
    final role = _getCurrentRole?.call();
    final trimmedOverride = apiType?.trim();
    if (role != null && role.isAdministrativeOnly) {
      if (trimmedOverride != null && trimmedOverride.isNotEmpty) {
        for (final allowed in administrativeApiTypes) {
          if (allowed.toLowerCase() == trimmedOverride.toLowerCase()) {
            return allowed;
          }
        }
      }
      return 'Documento Administrativo';
    }
    if (trimmedOverride != null && trimmedOverride.isNotEmpty) {
      return trimmedOverride;
    }
    return switch (type) {
      AttachmentType.xRay => 'Radiografia',
      AttachmentType.image => 'Foto',
      AttachmentType.document => 'Documento',
      AttachmentType.video => 'Video',
      AttachmentType.other => 'Outro',
    };
  }

  AttachmentType _parseApiType(dynamic raw) {
    final s = (raw ?? '').toString().toLowerCase();
    if (s.contains('radio') || s.contains('xray') || s.contains('raio')) {
      return AttachmentType.xRay;
    }
    if (s.contains('foto') || s.contains('image')) return AttachmentType.image;
    if (s.contains('doc') ||
        s.contains('laudo') ||
        s.contains('pdf') ||
        s.contains('tcle') ||
        s.contains('encaminha')) {
      return AttachmentType.document;
    }
    if (s.contains('video')) return AttachmentType.video;
    return AttachmentType.other;
  }

  /// Garante que a extensão real do arquivo seja preservada mesmo quando a descrição
  /// contém pontos (ex.: `"RX v1.2"` -> `"RX v1.2.jpg"` — HIGH-30).
  String _buildUploadFileName(File file, String? description) {
    final base = (description != null && description.trim().isNotEmpty)
        ? description.trim()
        : p.basename(file.path);
    final sanitized = base.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_');
    final fileExt = p.extension(file.path).toLowerCase();
    final descExt = p.extension(sanitized).toLowerCase();
    if (fileExt.isNotEmpty &&
        (descExt.isEmpty || !_knownExtensions.contains(descExt))) {
      return '$sanitized$fileExt';
    }
    return sanitized;
  }

  @override
  Future<List<Attachment>> getAttachments(String patientId) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final remoteAttachments = <Attachment>[];
    var remoteFetched = false;
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Anexos/paciente/$patientId');
        if (response.data is List) {
          remoteFetched = true;
          for (final item in response.data as List) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              final id = (map['id'] ?? map['Id'] ?? '').toString();
              final remoteUrl = _resolveAuthenticatedFileUrl(
                id,
                (map['url'] ?? map['Url'] ?? map['remoteUrl'])?.toString(),
              );
              final att = Attachment(
                id: id,
                patientId: patientId,
                remoteUrl: remoteUrl.isEmpty ? null : remoteUrl,
                type: _parseApiType(map['tipo'] ?? map['Tipo'] ?? map['type']),
                description: (map['nome'] ?? map['Nome'] ?? map['description'] ?? 'Exame').toString(),
                createdAt: DateTime.tryParse((map['createdAt'] ?? map['CreatedAt'] ?? '').toString())?.toLocal() ??
                    DateTime.now(),
                isSynced: true,
              );
              remoteAttachments.add(att);
            }
          }
        }
        if (!offlineAllowed) {
          remoteAttachments.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          return remoteAttachments;
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Erro ao buscar anexos remotos: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Erro ao buscar anexos remotos: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    final remoteIds = remoteAttachments.map((r) => r.id).toSet();
    final pendingDeletionIds = <String>{};
    final localAttachments = <Attachment>[];
    final localPathById = <String, String>{};
    final canUseUnsynced = await _canUseUnsyncedLocal();
    try {
      // Inclui tombstones pendentes apenas se pertencerem ao usuário atual (evita ocultar anexos reais de outro usuário).
      if (canUseUnsynced) {
        final allPendingDeletes = await (_localDb.select(_localDb.attachmentsLocal)
              ..where((t) => t.pendingDeletion.equals(true)))
            .get();
        for (final tomb in allPendingDeletes) {
          pendingDeletionIds.add(tomb.id);
        }
      }

      final query = _localDb.select(_localDb.attachmentsLocal)
        ..where((t) => t.patientId.equals(patientId));
      final results = await query.get();
      final existingLocalById = <String, AttachmentsLocalData>{
        for (final row in results) row.id: row,
      };

      for (final row in results) {
        if (row.pendingDeletion) {
          if (canUseUnsynced) {
            pendingDeletionIds.add(row.id);
          }
          continue;
        }
        if (remoteFetched && row.isSynced && !remoteIds.contains(row.id)) {
          await deleteStagedFileIfOwned(row.localPath);
          await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(row.id))).go();
          continue;
        }
        if (!row.isSynced && !canUseUnsynced) {
          continue;
        }
        final mapped = _mapSchemaToEntity(row);
        if (!remoteIds.contains(mapped.id)) {
          localAttachments.add(mapped);
        } else if (mapped.localPath != null &&
            mapped.localPath!.isNotEmpty &&
            !_isRemotePath(mapped.localPath)) {
          localPathById[mapped.id] = mapped.localPath!;
        }
      }

      if (remoteFetched) {
        for (final att in remoteAttachments) {
          if (pendingDeletionIds.contains(att.id)) continue;
          final existing = existingLocalById[att.id];
          if (existing != null && (!existing.isSynced || existing.pendingDeletion)) continue;
          // Preserva caminho local válido em disco em vez de sobrescrever com URL presa ao IP (HIGH-30).
          final existingPath = existing?.localPath;
          final keepLocalPath = existingPath != null &&
              existingPath.isNotEmpty &&
              !_isRemotePath(existingPath);
          if (keepLocalPath) {
            localPathById[att.id] = existingPath;
          }
          final toSave = keepLocalPath
              ? Attachment(
                  id: att.id,
                  patientId: att.patientId,
                  localPath: existingPath,
                  remoteUrl: att.remoteUrl,
                  type: att.type,
                  description: att.description,
                  createdAt: att.createdAt,
                  isSynced: true,
                )
              : att;
          await _saveLocal(toSave, responsiblePair: existing?.responsiblePair);
        }
      }
    } catch (e) {
      _logger.warning('Erro ao ler anexos locais: $e');
    }

    final visibleRemote = remoteAttachments
        .where((r) => !pendingDeletionIds.contains(r.id))
        .map((r) {
          final cachedPath = localPathById[r.id];
          if (cachedPath == null || cachedPath.isEmpty) return r;
          return Attachment(
            id: r.id,
            patientId: r.patientId,
            localPath: cachedPath,
            remoteUrl: r.remoteUrl,
            type: r.type,
            description: r.description,
            createdAt: r.createdAt,
            isSynced: r.isSynced,
          );
        })
        .toList();
    final merged = [...visibleRemote, ...localAttachments];
    merged.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return merged;
  }

  @override
  Future<Attachment> uploadAttachment(
    String patientId,
    File file,
    AttachmentType type, {
    String? description,
    String? apiType,
  }) async {
    final displayTitle = (description != null && description.trim().isNotEmpty)
        ? description.trim()
        : p.basename(file.path);
    final uploadFileName = _buildUploadFileName(file, description);

    if (OfflineDemoSession.isActive) {
      final demoAttachment = Attachment(
        id: OfflineDemoSession.newDemoUuid(),
        patientId: patientId,
        localPath: file.path,
        type: type,
        description: displayTitle,
        createdAt: DateTime.now(),
        isSynced: true,
      );
      await _saveLocal(demoAttachment, responsiblePair: _resolvedPair(patientId));
      return demoAttachment;
    }

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    try {
      final formData = FormData.fromMap({
        'file': await MultipartFile.fromFile(file.path, filename: uploadFileName),
      });
      final response = await _apiClient.instance.post(
        'Anexos/upload/$patientId',
        queryParameters: {'tipo': _typeToApiLabel(type, apiType: apiType)},
        data: formData,
        options: _pairOptions(patientId),
      );
      if (response.data is Map) {
        final map = Map<String, dynamic>.from(response.data as Map);
        final id = (map['id'] ?? map['Id'] ?? const Uuid().v4()).toString();
        final remoteUrl = _resolveAuthenticatedFileUrl(id, (map['url'] ?? map['Url'])?.toString());
        final uploaded = Attachment(
          id: id,
          patientId: patientId,
          localPath: offlineAllowed ? file.path : null,
          remoteUrl: remoteUrl.isEmpty ? null : remoteUrl,
          type: type,
          description: (map['nome'] ?? map['Nome'] ?? displayTitle).toString(),
          createdAt: DateTime.now(),
          isSynced: true,
        );
        await _saveLocal(
          uploaded,
          responsiblePair: (map['responsiblePair'] ?? map['ResponsiblePair'])?.toString() ??
              _resolvedPair(patientId),
        );
        return uploaded;
      }
      if (!offlineAllowed) {
        throw Exception('Resposta inválida do servidor ao anexar o arquivo.');
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status != null && status >= 400 && status < 500) {
        final data = e.response?.data;
        String? message;
        if (data is String && data.trim().isNotEmpty) {
          message = data.trim();
        } else if (data is Map) {
          message = (data['message'] ?? data['title'] ?? data['error'])?.toString();
        }
        throw Exception(
          message ?? 'O servidor rejeitou o anexo (HTTP $status).',
        );
      }
      if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        final data = e.response?.data;
        final msg = data is Map ? (data['message'] ?? data['title'] ?? data['error'])?.toString() : data?.toString();
        throw Exception(
          (msg != null && msg.trim().isNotEmpty)
              ? msg.trim()
              : 'Erro no servidor ao anexar arquivo (HTTP ${status ?? "desconhecido"}).',
        );
      }
      _logger.warning('Sem conexão/erro temporário no upload de anexo; salvando localmente para sincronizar: $e');
    } catch (e) {
      if (!offlineAllowed) rethrow;
      _logger.warning('Upload remoto de anexo falhou, salvando localmente: $e');
    }

    OfflinePolicy.ensureOfflineAllowed();
    if (!await _canUseUnsyncedLocal()) {
      throw const ForeignOfflineQueueException();
    }

    final resolvedOfflineApiType = (apiType != null && apiType.trim().isNotEmpty)
        ? _typeToApiLabel(type, apiType: apiType)
        : (_getCurrentRole?.call()?.isAdministrativeOnly == true
            ? 'Documento Administrativo'
            : null);

    final attachmentId = const Uuid().v4();
    var stagedPath = file.path;
    try {
      if (await file.exists()) {
        final stagingDir = await resolveStagingDirectory();
        final baseName = p.basename(file.path).replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        final targetPath = p.join(stagingDir.path, '${attachmentId}_$baseName');
        await file.copy(targetPath);
        stagedPath = targetPath;
      }
    } catch (copyErr) {
      _logger.warning('Aviso ao copiar anexo offline para diretório privado de staging: $copyErr');
    }

    final attachment = Attachment(
      id: attachmentId,
      patientId: patientId,
      localPath: stagedPath,
      type: type,
      description: displayTitle,
      createdAt: DateTime.now(),
      isSynced: false,
    );
    await _saveLocal(
      attachment,
      responsiblePair: _resolvedPair(patientId),
      apiType: resolvedOfflineApiType,
    );
    return attachment;
  }

  Future<Attachment?> _tryUploadRemote(
    String patientId,
    File file,
    AttachmentType type,
    String fileName, {
    String? responsiblePair,
    String? apiType,
  }) async {
    final formData = FormData.fromMap({
      'file': await MultipartFile.fromFile(file.path, filename: fileName),
    });
    final effectivePair = (responsiblePair != null && responsiblePair.trim().isNotEmpty)
        ? responsiblePair.trim()
        : _resolvedPair(patientId);
    final response = await _apiClient.instance.post(
      'Anexos/upload/$patientId',
      queryParameters: {'tipo': _typeToApiLabel(type, apiType: apiType)},
      data: formData,
      options: effectivePair != null
          ? Options(headers: {'X-Responsible-Pair': Uri.encodeComponent(effectivePair)})
          : null,
    );
    if (response.data is Map) {
      final map = Map<String, dynamic>.from(response.data as Map);
      final remoteId = (map['id'] ?? map['Id'] ?? const Uuid().v4()).toString();
      final remoteUrl = _resolveAuthenticatedFileUrl(remoteId, (map['url'] ?? map['Url'])?.toString());
      return Attachment(
        id: remoteId,
        patientId: patientId,
        localPath: file.path,
        remoteUrl: remoteUrl.isEmpty ? null : remoteUrl,
        type: type,
        description: (map['nome'] ?? map['Nome'] ?? fileName).toString(),
        createdAt: DateTime.now(),
        isSynced: true,
      );
    }
    return null;
  }

  @override
  Future<void> deleteAttachment(String id) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
      return;
    }

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final existing = offlineAllowed
        ? await (_localDb.select(_localDb.attachmentsLocal)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull()
        : null;

    if (offlineAllowed && existing != null && !existing.isSynced) {
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      // Nunca foi enviado ao servidor: remove cópia de staging (se houver) e registro local.
      await deleteStagedFileIfOwned(existing.localPath);
      await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
      return;
    }

    var deletedRemotely = false;
    try {
      await _apiClient.instance.delete('Anexos/$id');
      deletedRemotely = true;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404) {
        deletedRemotely = true;
      } else if (status != null && status >= 400 && status < 500) {
        final data = e.response?.data;
        final msg = data is Map ? (data['message'] ?? data['title'])?.toString() : data?.toString();
        throw Exception(msg ?? 'Sem permissão ou erro ao excluir anexo (HTTP $status).');
      } else {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          final data = e.response?.data;
          final msg = data is Map ? (data['message'] ?? data['title'] ?? data['error'])?.toString() : data?.toString();
          throw Exception(
            (msg != null && msg.trim().isNotEmpty)
                ? msg.trim()
                : 'Erro no servidor ao excluir anexo (HTTP ${status ?? "desconhecido"}).',
          );
        }
        if (!canWriteQueue) {
          throw const ForeignOfflineQueueException();
        }
        _logger.warning('Sem conexão/erro temporário ao excluir anexo ($id); enfileirando exclusão: $e');
      }
    }

    if (!offlineAllowed) return;

    try {
      if (deletedRemotely) {
        await deleteStagedFileIfOwned(existing?.localPath);
        await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
      } else if (existing != null) {
        await (_localDb.update(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).write(
          const AttachmentsLocalCompanion(
            pendingDeletion: Value(true),
            isSynced: Value(false),
          ),
        );
      } else {
        await _localDb.into(_localDb.attachmentsLocal).insertOnConflictUpdate(
          AttachmentsLocalCompanion(
            id: Value(id),
            patientId: const Value(''),
            type: Value(AttachmentType.other.name),
            createdAt: Value(DateTime.now()),
            isSynced: const Value(false),
            pendingDeletion: const Value(true),
          ),
        );
      }
    } catch (e) {
      _logger.warning('Erro ao atualizar estado local do anexo ($id): $e');
    }
  }

  @override
  Future<bool> syncPendingAttachment(String id) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return true;
    try {
      final row = await (_localDb.select(_localDb.attachmentsLocal)
            ..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (row == null) return true;

      if (row.pendingDeletion) {
        try {
          await _apiClient.instance.delete('Anexos/$id');
          await deleteStagedFileIfOwned(row.localPath);
          await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
          return true;
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          if (status == 404) {
            await deleteStagedFileIfOwned(row.localPath);
            await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
            return true;
          }
          // CRIT-11: Nunca transforma tombstone em registro fantasma nem descarta pedido em HTTP 403.
          if (status == 403) {
            _logger.warning('Exclusão pendente de anexo ($id) bloqueada para o perfil atual (HTTP 403); mantida na fila.');
            return false;
          }
          if (status == 400) {
            if (row.patientId.isEmpty) {
              await deleteStagedFileIfOwned(row.localPath);
              await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
            } else {
              await (_localDb.update(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).write(
                const AttachmentsLocalCompanion(
                  pendingDeletion: Value(false),
                  isSynced: Value(true),
                ),
              );
            }
            return true;
          }
          return false;
        }
      }

      final localPath = row.localPath;
      if (row.isSynced || localPath == null || localPath.isEmpty) return true;
      final file = File(localPath);
      if (!file.existsSync()) {
        await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
        return true;
      }
      final type = _decodeStoredType(row.type);
      final storedApiType = _decodeStoredApiType(row.type);
      final fileName = _buildUploadFileName(file, row.description);
      // Aguarda o paciente ser sincronizado antes de enviar o anexo, evitando deleção por HTTP 404 transitório.
      final unsyncedPatient = await (_localDb.select(_localDb.patientsLocal)
            ..where((t) => t.id.equals(row.patientId) & t.isSynced.equals(false)))
          .getSingleOrNull();
      if (unsyncedPatient != null) {
        _logger.info('Anexo pendente ($id) aguardando sincronização do paciente ${row.patientId}.');
        return false;
      }

      try {
        final uploaded = await _tryUploadRemote(
          row.patientId,
          file,
          type,
          fileName,
          responsiblePair: row.responsiblePair,
          apiType: storedApiType,
        );
        if (uploaded != null && uploaded.isSynced) {
          final isStagedCopy = await isInsideStagingDir(localPath);
          final toSave = isStagedCopy
              ? Attachment(
                  id: uploaded.id,
                  patientId: uploaded.patientId,
                  localPath: null,
                  remoteUrl: uploaded.remoteUrl,
                  type: uploaded.type,
                  description: uploaded.description,
                  createdAt: uploaded.createdAt,
                  isSynced: true,
                )
              : uploaded;
          await _saveLocal(toSave, responsiblePair: row.responsiblePair);
          if (uploaded.id != id) {
            await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
          }
          if (isStagedCopy) {
            await deleteStagedFileIfOwned(localPath);
          }
          return true;
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        // CRIT-11: Em HTTP 403, preserva o anexo pendente na fila local para sincronização por usuário autorizado.
        if (status == 403) {
          _logger.warning('Upload pendente de anexo ($id) recusado por permissão (HTTP 403); mantido na fila local.');
          return false;
        }
        if (status == 400 || status == 404) {
          await deleteStagedFileIfOwned(localPath);
          await (_localDb.delete(_localDb.attachmentsLocal)..where((t) => t.id.equals(id))).go();
          _logger.info('Anexo pendente inválido/órfão removido da fila: $id (HTTP $status)');
          return true;
        }
        rethrow;
      }
      return false;
    } catch (e) {
      _logger.warning('Erro ao sincronizar anexo pendente ($id): $e');
      return false;
    }
  }

  static String _encodeStoredType(AttachmentType type, String? apiType) {
    final trimmed = apiType?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return '${type.name}|$trimmed';
    }
    return type.name;
  }

  static AttachmentType _decodeStoredType(String raw) {
    final sep = raw.indexOf('|');
    final enumName = sep >= 0 ? raw.substring(0, sep) : raw;
    return AttachmentType.values.firstWhere(
      (e) => e.name == enumName,
      orElse: () => AttachmentType.other,
    );
  }

  static String? _decodeStoredApiType(String raw) {
    final sep = raw.indexOf('|');
    if (sep < 0 || sep + 1 >= raw.length) return null;
    final label = raw.substring(sep + 1).trim();
    return label.isEmpty ? null : label;
  }

  /// Decodifica o tipo persistido em `attachmentsLocal.type` (ex.: `'document|TCLE'` ou `'xRay'`)
  /// em rótulo legível consistente para a timeline offline e os estudos estatísticos.
  static String displayTypeLabel(String raw) {
    final apiLabel = _decodeStoredApiType(raw);
    if (apiLabel != null && apiLabel.isNotEmpty) {
      return apiLabel;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Outro';
    return switch (trimmed) {
      'xRay' => 'Radiografia',
      'image' => 'Foto',
      'document' => 'Documento',
      'video' => 'Vídeo',
      'other' => 'Outro',
      _ => trimmed,
    };
  }

  Future<void> _saveLocal(
    Attachment attachment, {
    String? responsiblePair,
    bool pendingDeletion = false,
    String? apiType,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      // Armazena URL relativa `/Anexos/{id}/file` quando não há localPath em disco,
      // evitando gravar IP fixo que quebra ao trocar de servidor (HIGH-30).
      final storedPath = (attachment.localPath != null && attachment.localPath!.isNotEmpty)
          ? attachment.localPath!
          : (attachment.id.isNotEmpty ? '/uploads/anexo/${attachment.id}' : (attachment.remoteUrl ?? ''));
      await _localDb.into(_localDb.attachmentsLocal).insertOnConflictUpdate(
        AttachmentsLocalCompanion(
          id: Value(attachment.id),
          patientId: Value(attachment.patientId),
          localPath: Value(storedPath),
          type: Value(_encodeStoredType(attachment.type, apiType)),
          description: Value(attachment.description ?? ''),
          responsiblePair: Value(responsiblePair),
          createdAt: Value(attachment.createdAt),
          isSynced: Value(attachment.isSynced),
          pendingDeletion: Value(pendingDeletion),
        ),
      );
    } catch (e) {
      _logger.warning('Erro ao salvar anexo no cache local (${attachment.id}): $e');
    }
  }

  Attachment _mapSchemaToEntity(dynamic row) {
    final id = row.id as String;
    final storedPath = row.localPath as String?;
    final isRemotePlaceholder = _isRemotePath(storedPath);
    final resolvedRemote = (row.isSynced as bool) && id.isNotEmpty
        ? _resolveAuthenticatedFileUrl(id, isRemotePlaceholder ? storedPath : null)
        : (isRemotePlaceholder ? storedPath : null);
    return Attachment(
      id: id,
      patientId: row.patientId as String,
      localPath: isRemotePlaceholder ? null : storedPath,
      remoteUrl: resolvedRemote,
      type: _decodeStoredType(row.type as String),
      description: row.description as String?,
      createdAt: row.createdAt as DateTime,
      isSynced: row.isSynced as bool,
    );
  }
}
