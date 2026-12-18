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

  /// Abre a URI no aplicativo padrão do sistema operacional (WhatsApp Mobile / Desktop / navegador).
  /// Aceita estritamente `https://wa.me/...`.
  static Future<bool> openUri(Uri uri) async {
    if (uri.scheme != 'https' || uri.host != 'wa.me') return false;
    if (kIsWeb) return false;
    try {
      final url = uri.toString();
      if (Platform.isAndroid) {
        final opened = await _launcherChannel.invokeMethod<bool>(
          'openUrl',
          {'url': url},
        );
        return opened ?? false;
      }
      if (Platform.isWindows) {
        final result = await Process.run(
          'rundll32',
          ['url.dll,FileProtocolHandler', url],
        );
        return result.exitCode == 0;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('open', [url]);
        return result.exitCode == 0;
      }
      if (Platform.isLinux) {
        final result = await Process.run('xdg-open', [url]);
        return result.exitCode == 0;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
