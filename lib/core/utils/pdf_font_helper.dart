import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Carrega e mantém em cache o tema tipográfico Unicode (Liberation Sans TTF)
/// para os documentos PDF do sistema, evitando glifos ausentes (`•`, `—`, acentos).
class PdfFontHelper {
  PdfFontHelper._();

  static pw.ThemeData? _cachedTheme;
  static Future<pw.ThemeData?>? _inFlightLoad;

  /// Retorna um [pw.ThemeData] com fontes Unicode embutidas (Regular + Bold).
  /// Caso os assets não estejam disponíveis (ex.: testes unitários sem binding),
  /// retorna `null` sem cachear a falha permanentemente para permitir nova tentativa.
  static Future<pw.ThemeData?> loadUnicodeTheme() {
    if (_cachedTheme != null) return Future.value(_cachedTheme);
    final existing = _inFlightLoad;
    if (existing != null) return existing;

    final future = _loadFontsInternal();
    _inFlightLoad = future;
    return future.whenComplete(() {
      if (identical(_inFlightLoad, future)) {
        _inFlightLoad = null;
      }
    });
  }

  static Future<pw.ThemeData?> _loadFontsInternal() async {
    try {
      final regularData = await rootBundle.load('assets/fonts/LiberationSans-Regular.ttf');
      final boldData = await rootBundle.load('assets/fonts/LiberationSans-Bold.ttf');
      final regular = pw.Font.ttf(regularData);
      final bold = pw.Font.ttf(boldData);
      final theme = pw.ThemeData.withFont(
        base: regular,
        bold: bold,
        italic: regular,
        boldItalic: bold,
      );
      _cachedTheme = theme;
      return theme;
    } catch (_) {
      return null;
    }
  }

  /// Cria um [pw.Document] já configurado com fonte Unicode quando disponível.
  static Future<pw.Document> createDocument({
    String? title,
    String? author,
  }) async {
    final theme = await loadUnicodeTheme();
    return pw.Document(
      title: title,
      author: author,
      theme: theme,
    );
  }
}
