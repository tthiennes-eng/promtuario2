import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Carrega e mantém em cache o tema tipográfico Unicode (Liberation Sans TTF)
/// para os documentos PDF do sistema, evitando glifos ausentes (`•`, `—`, acentos).
class PdfFontHelper {
  PdfFontHelper._();

  static pw.ThemeData? _cachedTheme;
  static bool _attemptedLoad = false;

  /// Retorna um [pw.ThemeData] com fontes Unicode embutidas (Regular + Bold).
  /// Caso os assets não estejam disponíveis (ex.: testes unitários sem binding),
  /// retorna `null` para permitir fallback seguro para a fonte padrão do `pdf`.
  static Future<pw.ThemeData?> loadUnicodeTheme() async {
    if (_attemptedLoad) return _cachedTheme;
    _attemptedLoad = true;
    try {
      final regularData = await rootBundle.load('assets/fonts/LiberationSans-Regular.ttf');
      final boldData = await rootBundle.load('assets/fonts/LiberationSans-Bold.ttf');
      final regular = pw.Font.ttf(regularData);
      final bold = pw.Font.ttf(boldData);
      _cachedTheme = pw.ThemeData.withFont(
        base: regular,
        bold: bold,
        italic: regular,
        boldItalic: bold,
      );
    } catch (_) {
      _cachedTheme = null;
    }
    return _cachedTheme;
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
