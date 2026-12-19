import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../network/api_client.dart';

/// Diálogo reutilizável para configurar o IP do servidor.
void showServerIpDialog(BuildContext context, WidgetRef ref) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  showDialog<void>(
    context: context,
    builder: (_) => _ServerIpDialog(messenger: messenger),
  );
}

class _ServerIpDialog extends ConsumerStatefulWidget {
  final ScaffoldMessengerState? messenger;

  const _ServerIpDialog({required this.messenger});

  @override
  ConsumerState<_ServerIpDialog> createState() => _ServerIpDialogState();
}

class _ServerIpDialogState extends ConsumerState<_ServerIpDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: ref.read(serverIpProvider));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final newIp = _controller.text.trim();
    final validationError = ApiClient.validateServerHost(newIp);
    if (validationError != null) {
      setState(() => _errorText = validationError);
      return;
    }
    final saved = await ref.read(serverIpProvider.notifier).updateIp(newIp);
    if (!mounted) return;
    if (!saved) {
      setState(() => _errorText = 'Endereço de servidor inválido.');
      return;
    }
    Navigator.pop(context);
    widget.messenger?.showSnackBar(
      SnackBar(
        content: Text('Servidor configurado para: ${ApiClient.resolveOrigin(newIp)}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.dns_outlined, color: Color(0xFF006494)),
          SizedBox(width: 12),
          Text('Configurar Servidor'),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Informe o endereço IP ou domínio do servidor (domínios públicos utilizam HTTPS por padrão).',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _controller,
            onChanged: (_) {
              if (_errorText != null) {
                setState(() => _errorText = null);
              }
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'IP ou Host do Servidor',
              hintText: 'ex: localhost, 192.168.0.3 ou https://sigodonto.ufma.br',
              errorText: _errorText,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.computer),
            ),
            keyboardType: TextInputType.url,
            autofocus: true,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              ActionChip(
                avatar: const Icon(Icons.home_outlined, size: 16),
                label: const Text('Usar localhost (este PC)'),
                onPressed: () {
                  _controller.text = ServerIpNotifier.defaultIp;
                  if (_errorText != null) {
                    setState(() => _errorText = null);
                  }
                },
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF006494),
            foregroundColor: Colors.white,
          ),
          child: const Text('Salvar Configuração'),
        ),
      ],
    );
  }
}
