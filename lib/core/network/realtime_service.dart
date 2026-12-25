import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:signalr_netcore/signalr_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../security/storage_service.dart';
import 'api_client.dart';

/// Serviço responsável pela comunicação em tempo real via SignalR.
/// Usa leitura dinâmica do JWT no reconnect e registra listeners mesmo antes de init().
class RealtimeService {
  final StorageService _storage;
  final String _serverIp;
  final Future<String?> Function()? _onRefreshToken;
  HubConnection? _hubConnection;
  Completer<void>? _initCompleter;
  int? _initGeneration;
  int _generation = 0;
  final Map<String, List<void Function(List<Object?>?)>> _listeners = {};
  final Map<String, int> _patientGroupRefCounts = {};
  final Set<String> _joinedOnCurrentConnection = {};
  final Map<String, Timer> _pendingLeaveTimers = {};
  final Map<String, Future<void>> _patientGroupOps = {};
  final _logger = Logger('RealtimeService');

  RealtimeService(
    this._storage,
    this._serverIp, {
    Future<String?> Function()? onRefreshToken,
  }) : _onRefreshToken = onRefreshToken;

  static bool _isJwtExpiredOrExpiringSoon(String token, {Duration skew = const Duration(seconds: 60)}) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return false;
      final normalized = base64Url.normalize(parts[1]);
      final decoded = utf8.decode(base64Url.decode(normalized));
      final payload = jsonDecode(decoded);
      if (payload is! Map) return false;
      final exp = payload['exp'];
      final expSeconds = exp is num ? exp.toInt() : int.tryParse(exp?.toString() ?? '');
      if (expSeconds == null) return false;
      final expiry = DateTime.fromMillisecondsSinceEpoch(expSeconds * 1000, isUtc: true);
      return DateTime.now().toUtc().add(skew).isAfter(expiry);
    } catch (_) {
      return false;
    }
  }

  Future<String> _resolveValidAccessToken() async {
    var token = await _storage.getAccessToken();
    if (token == null || token.isEmpty || _isJwtExpiredOrExpiringSoon(token)) {
      if (_onRefreshToken != null) {
        try {
          final refreshed = await _onRefreshToken();
          if (refreshed != null && refreshed.isNotEmpty) {
            token = refreshed;
          }
        } catch (e) {
          _logger.warning('Falha ao renovar JWT para reconexão SignalR: $e');
        }
      }
    }
    return token ?? '';
  }

  Future<void> _enqueuePatientGroupOp(String patientId, Future<void> Function() action) {
    final previous = _patientGroupOps[patientId] ?? Future<void>.value();
    final next = previous.catchError((_) {}).then((_) => action());
    _patientGroupOps[patientId] = next;
    next.whenComplete(() {
      if (identical(_patientGroupOps[patientId], next)) {
        _patientGroupOps.remove(patientId);
      }
    });
    return next;
  }

  Future<void> _rejoinActivePatientGroups(HubConnection connection) async {
    if (connection.state != HubConnectionState.Connected) return;
    _joinedOnCurrentConnection.clear();
    final activeIds = List<String>.from(_patientGroupRefCounts.keys);
    for (final pid in activeIds) {
      if ((_patientGroupRefCounts[pid] ?? 0) <= 0) continue;
      await _enqueuePatientGroupOp(pid, () async {
        if ((_patientGroupRefCounts[pid] ?? 0) <= 0) return;
        if (!identical(_hubConnection, connection) ||
            connection.state != HubConnectionState.Connected) {
          return;
        }
        try {
          await connection.invoke('JoinPatientGroup', args: [pid]);
          if (identical(_hubConnection, connection) &&
              (_patientGroupRefCounts[pid] ?? 0) > 0) {
            _joinedOnCurrentConnection.add(pid);
          }
        } catch (e) {
          _logger.fine('Aviso ao ingressar no grupo clínico do paciente $pid: $e');
        }
      });
    }
  }

  /// Inscreve a conexão SignalR no grupo do paciente (com contagem de referências),
  /// permitindo que Alunos recebam `ProntuarioUpdated` em tempo real.
  Future<void> joinPatientGroup(String patientId) async {
    final normalized = patientId.trim();
    if (normalized.isEmpty) return;

    // Cancela saída pendente de um invalidateSelf() recente.
    final pendingLeave = _pendingLeaveTimers.remove(normalized);
    final hadPendingLeave = pendingLeave != null;
    pendingLeave?.cancel();

    final prev = _patientGroupRefCounts[normalized] ?? 0;
    _patientGroupRefCounts[normalized] = prev + 1;
    // Só dispensa novo JoinPatientGroup se a conexão atual já confirmou inscrição neste grupo.
    if ((prev > 0 || hadPendingLeave) &&
        _joinedOnCurrentConnection.contains(normalized)) {
      return;
    }

    await _enqueuePatientGroupOp(normalized, () async {
      if ((_patientGroupRefCounts[normalized] ?? 0) <= 0) return;
      final conn = _hubConnection;
      if (conn != null && conn.state == HubConnectionState.Connected) {
        if (_joinedOnCurrentConnection.contains(normalized)) return;
        try {
          await conn.invoke('JoinPatientGroup', args: [normalized]);
          if (identical(_hubConnection, conn) &&
              (_patientGroupRefCounts[normalized] ?? 0) > 0) {
            _joinedOnCurrentConnection.add(normalized);
          }
        } catch (e) {
          _logger.fine('Aviso ao entrar em JoinPatientGroup($normalized): $e');
        }
      }
    });
  }

  /// Remove a inscrição do grupo do paciente quando não houver mais telas/providers observando,
  /// usando curto período de carência para evitar corrida Leave/Join durante `ref.invalidateSelf()`.
  Future<void> leavePatientGroup(String patientId) async {
    final normalized = patientId.trim();
    if (normalized.isEmpty) return;
    final prev = _patientGroupRefCounts[normalized] ?? 0;
    if (prev <= 1) {
      _patientGroupRefCounts.remove(normalized);
      _pendingLeaveTimers[normalized]?.cancel();
      final scheduledGen = _generation;
      _pendingLeaveTimers[normalized] = Timer(const Duration(milliseconds: 450), () {
        _pendingLeaveTimers.remove(normalized);
        if (scheduledGen != _generation) return;
        if ((_patientGroupRefCounts[normalized] ?? 0) > 0) return;
        unawaited(_enqueuePatientGroupOp(normalized, () async {
          if (scheduledGen != _generation) return;
          if ((_patientGroupRefCounts[normalized] ?? 0) > 0) return;
          _joinedOnCurrentConnection.remove(normalized);
          final conn = _hubConnection;
          if (conn != null && conn.state == HubConnectionState.Connected) {
            try {
              await conn.invoke('LeavePatientGroup', args: [normalized]);
            } catch (_) {}
          }
        }));
      });
    } else {
      _patientGroupRefCounts[normalized] = prev - 1;
    }
  }

  /// Inicializa a conexão autenticada com o Hub do SignalR.
  Future<void> init() async {
    final currentState = _hubConnection?.state;
    if (currentState == HubConnectionState.Connected ||
        currentState == HubConnectionState.Connecting ||
        currentState == HubConnectionState.Reconnecting) {
      return;
    }

    if (_initCompleter != null && _initGeneration == _generation) {
      return _initCompleter!.future;
    }

    final gen = ++_generation;
    final completer = Completer<void>();
    _initCompleter = completer;
    _initGeneration = gen;

    try {
      final initialToken = await _resolveValidAccessToken();
      if (gen != _generation) return;
      if (initialToken.isEmpty) {
        _logger.warning('Tentativa de conexão SignalR sem token de acesso.');
        return;
      }

      // Encerra qualquer instância anterior antes de criar nova conexão
      final previous = _hubConnection;
      _hubConnection = null;
      _joinedOnCurrentConnection.clear();
      if (previous != null) {
        try {
          await previous.stop();
        } catch (_) {}
      }
      if (gen != _generation) return;

      final httpOptions = HttpConnectionOptions(
        // Busca sempre o token válido mais recente, renovando se estiver expirado
        accessTokenFactory: _resolveValidAccessToken,
        logMessageContent: kDebugMode,
      );

      final url = '${ApiClient.resolveOrigin(_serverIp)}/hubs/clinic';
      _logger.info('Iniciando conexão SignalR em: $url');

      final connection = HubConnectionBuilder()
          .withUrl(url, options: httpOptions)
          .withAutomaticReconnect()
          .build();

      // Aplica todos os listeners que já foram registrados antes da inicialização do Hub
      _listeners.forEach((methodName, callbacks) {
        for (final cb in callbacks) {
          connection.on(methodName, cb);
        }
      });

      connection.onreconnected(({connectionId}) {
        if (gen == _generation && identical(_hubConnection, connection)) {
          _joinedOnCurrentConnection.clear();
          unawaited(_rejoinActivePatientGroups(connection));
        }
      });

      if (gen != _generation) return;
      _hubConnection = connection;

      try {
        await connection.start();
        if (gen != _generation) {
          if (identical(_hubConnection, connection)) {
            _hubConnection = null;
          }
          try {
            await connection.stop();
          } catch (_) {}
          return;
        }
        _logger.info('Conexão SignalR estabelecida com sucesso.');
        await _rejoinActivePatientGroups(connection);
      } catch (e) {
        _logger.severe('Falha ao conectar no SignalR: $e');
      }
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
      if (identical(_initCompleter, completer)) {
        _initCompleter = null;
        _initGeneration = null;
      }
    }
  }

  /// Registra um ouvinte para eventos enviados pelo servidor (funciona antes ou depois de init()).
  void on(String methodName, void Function(List<Object?>?) callback) {
    final list = _listeners.putIfAbsent(methodName, () => []);
    if (!list.contains(callback)) {
      list.add(callback);
      _hubConnection?.on(methodName, callback);
    }
  }

  /// Remove um ouvinte específico previamente registrado.
  void off(String methodName, void Function(List<Object?>?) callback) {
    final list = _listeners[methodName];
    list?.remove(callback);
    if (list != null && list.isEmpty) {
      _listeners.remove(methodName);
    }
    _hubConnection?.off(methodName, method: callback);
  }

  /// Encerra a conexão atual e invalida qualquer init() concorrente em andamento.
  Future<void> stop() async {
    _generation++;
    _joinedOnCurrentConnection.clear();
    for (final timer in _pendingLeaveTimers.values) {
      timer.cancel();
    }
    _pendingLeaveTimers.clear();
    final pendingCompleter = _initCompleter;
    _initCompleter = null;
    _initGeneration = null;
    if (pendingCompleter != null && !pendingCompleter.isCompleted) {
      pendingCompleter.complete();
    }
    final conn = _hubConnection;
    _hubConnection = null;
    if (conn != null) {
      try {
        await conn.stop();
      } catch (_) {}
    }
    _logger.info('Conexão SignalR encerrada.');
  }
}

final realtimeServiceProvider = Provider((ref) {
  final storage = ref.watch(storageServiceProvider);
  final serverIp = ref.watch(serverIpProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  final service = RealtimeService(
    storage,
    serverIp,
    onRefreshToken: () async {
      if (disposed) return null;
      return ref.read(apiClientProvider).refreshAccessToken(notifyOnExpired: true);
    },
  );
  ref.onDispose(() {
    service.stop();
  });
  return service;
});
