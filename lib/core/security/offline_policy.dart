import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Exceção lançada em dispositivos móveis (Android/iOS) quando não há conexão
/// ativa com o servidor da clínica, já que o modo offline é restrito aos computadores.
class OfflineDisabledException implements Exception {
  final String message;

  const OfflineDisabledException([
    this.message =
        'Sem conexão com o servidor da clínica. O modo offline está desativado em celulares para proteger os dados dos pacientes. Conecte-se ao Wi-Fi da clínica e tente novamente.',
  ]);

  @override
  String toString() => message;
}

/// Exceção lançada no desktop quando existem alterações offline pendentes de outro usuário
/// neste computador e o usuário atual tenta enfileirar novas gravações offline.
class ForeignOfflineQueueException implements Exception {
  final String message;

  const ForeignOfflineQueueException([
    this.message =
        'Existem alterações offline pendentes de outro usuário neste computador. Conecte-se ao servidor para salvar diretamente ou aguarde o usuário anterior sincronizar/descartar as pendências.',
  ]);

  @override
  String toString() => message;
}

/// Política central que restringe o modo offline (cache SQLite e fila de sincronização)
/// apenas aos computadores da clínica (Windows, Linux, macOS).
///
/// Em celulares (Android/iOS), o aplicativo opera em modo estritamente online:
/// - Nenhum paciente, prontuário ou anexo é gravado no banco local em disco;
/// - Leituras e gravações exigem conexão ativa com o servidor da clínica;
/// - Qualquer resíduo legado de `db.sqlite`, PDFs ou anexos temporários é removido do aparelho.
class OfflinePolicy {
  OfflinePolicy._();

  /// Permite simular celular (`false`) ou computador (`true`) em testes automatizados.
  @visibleForTesting
  static bool? debugOverrideOfflineEnabled;

  /// Retorna `true` quando o dispositivo é um celular/tablet mobile (Android/iOS).
  static bool get isMobileDevice =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Retorna `true` somente nos computadores da clínica (desktop).
  /// Em celulares (Android/iOS), retorna `false`.
  static bool get isOfflineModeEnabled {
    final override = debugOverrideOfflineEnabled;
    if (override != null) return override;
    if (kIsWeb) return false;
    return !isMobileDevice;
  }

  /// Retorna `true` quando o aplicativo deve operar em modo estritamente online (celulares).
  static bool get isOnlineOnly => !isOfflineModeEnabled;

  /// Indica se o erro corresponde a falha de conectividade/rede (e não resposta HTTP 4xx/5xx do servidor).
  static bool isConnectivityError(Object error) {
    if (error is SocketException) return true;
    if (error is DioException) {
      if (error.response != null) return false;
      if (error.type == DioExceptionType.badCertificate ||
          error.type == DioExceptionType.cancel) {
        return false;
      }
      return error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.error is SocketException;
    }
    return false;
  }

  /// Garante que o modo offline está habilitado; em celulares lança [OfflineDisabledException].
  static void ensureOfflineAllowed([String? customMessage]) {
    if (!isOfflineModeEnabled) {
      throw customMessage != null
          ? OfflineDisabledException(customMessage)
          : const OfflineDisabledException();
    }
  }

  /// Garante que exportação de arquivos locais (PDF/CSV) está permitida no dispositivo.
  /// Restrita aos computadores da clínica para impedir retenção de PHI na memória de celulares.
  static void ensureLocalExportAllowed([String? customMessage]) {
    if (!isOfflineModeEnabled) {
      throw OfflineDisabledException(
        customMessage ??
            'A exportação de arquivos locais (PDF/CSV) está disponível apenas nos computadores da clínica para proteger os dados dos pacientes.',
      );
    }
  }

  /// Remove arquivos legados de banco SQLite local, PDFs/relatórios, staging de uploads e anexos temporários
  /// no aparelho quando o modo offline está desativado (celulares).
  static Future<void> purgeMobileLocalArtifacts() async {
    if (isOfflineModeEnabled || kIsWeb) return;
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final dbPath = p.join(docsDir.path, 'db.sqlite');
      for (final suffix in const ['', '-wal', '-shm', '-journal']) {
        final f = File('$dbPath$suffix');
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
      for (final folderName in const ['SIGOdonto_Anexos', 'SIGOdonto_PDFs']) {
        final legacyDir = Directory(p.join(docsDir.path, folderName));
        if (await legacyDir.exists()) {
          try {
            await legacyDir.delete(recursive: true);
          } catch (_) {}
        }
      }
      if (await docsDir.exists()) {
        await for (final entity in docsDir.list(followLinks: false)) {
          if (entity is File) {
            final name = p.basename(entity.path).toLowerCase();
            if (name.startsWith('relatorio_producao_academica_') ||
                name.startsWith('relatorio_academico_') ||
                name.startsWith('relatorio_estatistico_') ||
                name.startsWith('estudo_estatistico_anonimizado_')) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {}

    try {
      final supportDir = await getApplicationSupportDirectory();
      final stagingDir = Directory(p.join(supportDir.path, 'pending_uploads'));
      if (await stagingDir.exists()) {
        try {
          await stagingDir.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}

    try {
      final tempDir = await getTemporaryDirectory();
      for (final subDirName in const [
        'sigodonto_mobile_upload',
        'sigodonto_mobile_preview',
        'file_picker',
      ]) {
        final subDir = Directory(p.join(tempDir.path, subDirName));
        if (await subDir.exists()) {
          try {
            await subDir.delete(recursive: true);
          } catch (_) {}
        }
      }
      if (await tempDir.exists()) {
        await for (final entity in tempDir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            final name = p.basename(entity.path).toLowerCase();
            final ext = p.extension(name);
            if (const {
              '.dcm', '.dicom', '.pdf', '.doc', '.docx', '.xls', '.xlsx',
              '.txt', '.md', '.csv', '.json', '.xml', '.rtf', '.tif', '.tiff',
              '.jpg', '.jpeg', '.png', '.webp', '.bmp', '.gif', '.heic',
              '.log', '.bin',
            }.contains(ext)) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {}
  }
}
