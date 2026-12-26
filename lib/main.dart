import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/router/app_router.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/core/theme/theme_viewmodel.dart';
import 'package:promt/core/network/sync_service.dart';

void main() async {
  try {
    WidgetsFlutterBinding.ensureInitialized();

    Logger.root.level = kDebugMode ? Level.ALL : Level.WARNING;
    Logger.root.onRecord.listen((record) {
      debugPrint('${record.level.name}: ${record.time}: ${record.message}');
    });

    // Em celulares (modo somente online), garante limpeza imediata de artefatos locais/temporários na abertura.
    if (!OfflinePolicy.isOfflineModeEnabled) {
      unawaited(OfflinePolicy.purgeMobileLocalArtifacts());
    }

    // Inicializa localização e define como padrão
    await initializeDateFormatting('pt_BR', null);
    Intl.defaultLocale = 'pt_BR';

    final container = ProviderContainer();
    
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        container.read(syncServiceProvider).startAutoSync();
      } catch (e) {
        debugPrint('Erro ao iniciar SyncService: $e');
      }
    });

    runApp(
      UncontrolledProviderScope(
        container: container,
        child: const OdontoClinicaApp(),
      ),
    );
  } catch (e, stack) {
    debugPrint('Erro fatal na inicialização: $e');
    debugPrint(stack.toString());
  }
}

class OdontoClinicaApp extends ConsumerStatefulWidget {
  const OdontoClinicaApp({super.key});

  @override
  ConsumerState<OdontoClinicaApp> createState() => _OdontoClinicaAppState();
}

class _OdontoClinicaAppState extends ConsumerState<OdontoClinicaApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Limpa arquivos temporários de anexos/DICOM apenas no encerramento do app (detached),
    // preservando o arquivo durante paused/inactive enquanto o visualizador externo abre.
    if (state == AppLifecycleState.detached && !OfflinePolicy.isOfflineModeEnabled) {
      unawaited(OfflinePolicy.purgeMobileLocalArtifacts());
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(themeViewModelProvider);

    return MaterialApp.router(
      title: 'SIGOdonto — UFMA',
      debugShowCheckedModeBanner: false,
      locale: const Locale('pt', 'BR'),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('pt', 'BR'),
      ],
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
