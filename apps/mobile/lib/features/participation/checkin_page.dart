import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'participation_panel.dart';
import 'participation_repository.dart';
import 'participation_store.dart';

class CheckinPage extends ConsumerStatefulWidget {
  const CheckinPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<CheckinPage> createState() => _CheckinState();
}

class _CheckinState extends ConsumerState<CheckinPage>
    with WidgetsBindingObserver {
  late ParticipationStore store;
  String get base => 'v1/experiences/${widget.id}';
  @override
  void initState() {
    super.initState();
    store = ref.read(participationStoreProvider('$base/participation'));
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) store.resume();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) {
      store.resume();
    } else {
      store.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    store.pause();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(participationStoreProvider('$base/participation'));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Check-in'),
        actions: [
          IconButton(
            tooltip: 'Atualizar check-in',
            onPressed: () => store.load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListenableBuilder(
              listenable: store,
              builder: (context, _) {
                final d = store.document;
                final owner = d?['is_owner'] == true;
                final actions = ((d?['actions'] as List?) ?? []).cast<String>();
                final result = store.transient;
                return ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Text(
                      owner
                          ? 'Receba quem chegar pela portaria'
                          : 'Mostre seu código ao organizador',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      owner
                          ? 'Lá você marca as entradas pelo nome ou confere o código de quem tem conta.'
                          : 'Quem está na entrada confere você e valida este código temporário. O código sozinho não concede participação.',
                    ),
                    const SizedBox(height: 16),
                    if (store.loading || store.busy)
                      const LinearProgressIndicator(
                        semanticsLabel: 'Conferindo check-in',
                      ),
                    if (store.issue != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(participationMessage(store.issue)),
                        ),
                      ),
                    if (d == null && !store.loading)
                      OutlinedButton(
                        onPressed: () => store.load(),
                        child: const Text('Consultar situação atual'),
                      ),
                    if (d != null) ...[
                      if (d['external_ticket'] == true)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 16),
                          child: Text(externalAttendanceNotice),
                        ),
                      if (d['checked_in'] == true)
                        Semantics(
                          liveRegion: true,
                          child: Text('Check-in confirmado'),
                        ),
                      if (owner)
                        FilledButton.icon(
                          onPressed: () => context.pushReplacement(
                            '/experiences/${widget.id}/door',
                          ),
                          icon: const Icon(Icons.how_to_reg_outlined),
                          label: const Text('Abrir a portaria'),
                        ),
                      if (!owner && actions.contains('checkin_credential'))
                        FilledButton.tonalIcon(
                          onPressed: store.busy
                              ? null
                              : () => store.command(
                                  'POST',
                                  '$base/check-in-credential',
                                  credential: true,
                                  keepResult: true,
                                  reload: false,
                                ),
                          icon: const Icon(Icons.confirmation_number_outlined),
                          label: Text(
                            result?['code'] != null
                                ? 'Gerar novo código'
                                : 'Gerar meu código',
                          ),
                        ),
                      if (!owner &&
                          !actions.contains('checkin_credential') &&
                          d['checked_in'] != true)
                        const Text(
                          'Check-in indisponível. É preciso ter participação confirmada e estar na janela permitida.',
                        ),
                    ],
                    if (result?['code'] case final String code) ...[
                      const SizedBox(height: 24),
                      Semantics(
                        label: 'Código temporário: $code',
                        child: Text(
                          [
                            for (var i = 0; i < code.length; i += 4)
                              code.substring(i, (i + 4).clamp(0, code.length)),
                          ].join('-'),
                          style: Theme.of(context).textTheme.headlineMedium,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Este código expira em poucos minutos. Gerar outro invalida o anterior. Se ele desaparecer, atualize a situação e gere um novo.',
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
