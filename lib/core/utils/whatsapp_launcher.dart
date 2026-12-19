import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

/// Utilitário para montar e abrir links oficiais do WhatsApp (`https://wa.me/...`)
/// sem custo de API externa e sem dependências nativas extras.
class WhatsAppLauncher {
  WhatsAppLauncher._();

  static const MethodChannel _launcherChannel = MethodChannel('sigodonto/launcher');

  /// Normaliza um telefone brasileiro para o formato E.164 apenas dígitos (ex.: `5511999998888`).
  /// Retorna `null` se o número não possuir dígitos suficientes.
  static String? normalizeBrazilPhone(String? rawPhone) {
    if (rawPhone == null) return null;
    var digits = rawPhone.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return null;

    // Remove zero de tronco nacional (ex.: 011999998888 -> 11999998888)
    while (digits.startsWith('0') && digits.length > 10) {
      digits = digits.substring(1);
    }

    if (digits.length == 10 || digits.length == 11) {
      digits = '55$digits';
    }

    if (digits.length < 12 || digits.length > 15) {
      return null;
    }
    return digits;
  }

  /// Monta a mensagem padrão de confirmação de consulta da Clínica Escola.
  static String buildAppointmentReminderMessage({
    required String patientName,
    required DateTime startTime,
    required String clinicName,
    String? procedureName,
    String? studentName,
  }) {
    final localStart = startTime.isUtc ? startTime.toLocal() : startTime;
    final dateStr = DateFormat('dd/MM/yyyy').format(localStart);
    final timeStr = DateFormat('HH:mm').format(localStart);
    final firstName = patientName.trim().isEmpty
        ? 'Paciente'
        : patientName.trim().split(RegExp(r'\s+')).first;

    final buffer = StringBuffer()
      ..write('Olá, $firstName! Lembramos da sua consulta odontológica na ')
      ..write('$clinicName no dia $dateStr às $timeStr.');

    if (procedureName != null && procedureName.trim().isNotEmpty) {
      buffer.write(' Procedimento previsto: ${procedureName.trim()}.');
    }
    if (studentName != null &&
        studentName.trim().isNotEmpty &&
        studentName.trim().toLowerCase() != 'não informado' &&
        studentName.trim().toLowerCase() != 'não atribuído') {
      buffer.write(' Atendimento com: ${studentName.trim()}.');
    }

    buffer.write(
      ' Por favor, responda SIM para confirmar sua presença ou avise caso precise reagendar.',
    );
    return buffer.toString();
  }

  /// Gera a URI oficial `https://wa.me/<telefone>?text=<mensagem>`.
  /// Retorna `null` se o telefone for inválido.
  static Uri? buildWhatsAppUri({
    required String? phone,
    required String message,
  }) {
    final normalized = normalizeBrazilPhone(phone);
    if (normalized == null) return null;
    return Uri.https('wa.me', '/$normalized', {'text': message});
  }

  /// Motivo da última falha ao abrir URI externa (útil para feedback ao usuário em Web/iOS).
  static String? lastFailureReason;

  /// Abre a URI no aplicativo padrão do sistema operacional (WhatsApp Mobile / Desktop / navegador).
  /// Aceita estritamente `https://wa.me/...`.
  static Future<bool> openUri(Uri uri) async {
    lastFailureReason = null;
    if (uri.scheme != 'https' || uri.host != 'wa.me') {
      lastFailureReason = 'Link do WhatsApp inválido.';
      return false;
    }
    final url = uri.toString();
    if (kIsWeb) {
      lastFailureReason =
          'Abertura automática do WhatsApp indisponível no navegador Web. Copie o link para abrir manualmente.';
      return false;
    }
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        try {
          final opened = await _launcherChannel.invokeMethod<bool>(
            'openUrl',
            {'url': url},
          );
          if (opened == true) return true;
          lastFailureReason = Platform.isIOS
              ? 'Não foi possível abrir o WhatsApp no iOS. Verifique se o aplicativo está instalado.'
              : 'Não foi possível abrir o WhatsApp no dispositivo.';
          return false;
        } on MissingPluginException {
          lastFailureReason = Platform.isIOS
              ? 'Integração nativa de abertura externa não configurada para iOS. Copie o link manualmente.'
              : 'Integração nativa de abertura externa indisponível neste dispositivo.';
          return false;
        }
      }
      if (Platform.isWindows) {
        final result = await Process.run(
          'rundll32',
          ['url.dll,FileProtocolHandler', url],
        );
        if (result.exitCode == 0) return true;
        lastFailureReason = 'Não foi possível acionar o navegador no Windows.';
        return false;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('open', [url]);
        if (result.exitCode == 0) return true;
        lastFailureReason = 'Não foi possível abrir o link no macOS.';
        return false;
      }
      if (Platform.isLinux) {
        final result = await Process.run('xdg-open', [url]);
        if (result.exitCode == 0) return true;
        lastFailureReason = 'Não foi possível abrir o link via xdg-open no Linux.';
        return false;
      }
      lastFailureReason = 'Plataforma não suportada para abertura automática de links.';
      return false;
    } catch (_) {
      lastFailureReason = 'Falha inesperada ao abrir o WhatsApp.';
      return false;
    }
  }
}
