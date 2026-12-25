import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// A list pasted from a chat or notes becomes one invitation per line.
class NamesPage extends ConsumerStatefulWidget {
  const NamesPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<NamesPage> createState() => _NamesPageState();
}

class _NamesPageState extends OrganizerState<NamesPage> {
  static const batch = 100;
  late final base = '${eventApi(widget.id)}/guest-list';
  final names = TextEditingController(), group = TextEditingController();
  Set<String>? moments;
  int saved = 0;
  bool sending = false;
  ParticipationStore get summary => store('$base/summary');
  ParticipationStore get target => store('$base/names');
  @override
  List<String> get paths => ['$base/summary', '$base/names'];
  @override
  Future<void> reload() => summary.resume();

  @override
  void dispose() {
    names.dispose();
    group.dispose();
    super.dispose();
  }

  Future<void> _save(List<String> all) async {
    final options = ListTotals.of(summary.document)?.moments ?? const [];
    setState(() {
      sending = true;
      saved = 0;
    });
    var rest = all;
    while (rest.isNotEmpty) {
      final part = rest.take(batch).toList();
      final ok = await run(
        target,
        'POST',
        '$base/names',
        reload: false,
        body: {
          'names': part,
          if (group.text.trim().isNotEmpty) 'group_label': group.text.trim(),
          if (options.isNotEmpty)
            'moment_ids': (moments ?? options.map((m) => m.id).toSet())
                .toList(),
        },
      );
      if (!mounted) return;
      if (!ok) break;
      rest = rest.skip(part.length).toList();
      // What is still in the field is exactly what was not saved.
      setState(() {
        saved += part.length;
        names.text = rest.join('\n');
      });
    }
    setState(() => sending = false);
    if (rest.isEmpty) {
      say(
        all.length == 1 ? 'Convite criado.' : '${all.length} convites criados.',
      );
      if (context.canPop()) context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return ListenableBuilder(
      listenable: Listenable.merge([summary, target]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final all = parseNames(names.text);
        final long = all.where((n) => n.length > 120).length;
        final repeated =
            all.length - {for (final n in all) n.toLowerCase()}.length;
        final options = ListTotals.of(summary.document)?.moments ?? const [];
        return Scaffold(
          appBar: AppBar(title: const Text('Colar nomes')),
          bottomNavigationBar: FormFooter(
            children: [
              FilledButton(
                onPressed: sending || all.isEmpty || long > 0
                    ? null
                    : () => _save(all),
                child: Text(
                  sending
                      ? 'Salvando…'
                      : all.isEmpty
                      ? 'Criar convites'
                      : all.length == 1
                      ? 'Criar 1 convite'
                      : 'Criar ${all.length} convites',
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                        children: [
                          const Text(
                            'Cole ou digite um nome por linha. Cada linha vira um convite. Famílias e acompanhantes você ajusta depois.',
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: names,
                            minLines: 8,
                            maxLines: 10,
                            enabled: !sending,
                            autofocus: true,
                            textCapitalization: TextCapitalization.words,
                            keyboardType: TextInputType.multiline,
                            decoration: const InputDecoration(
                              labelText: 'Nomes',
                              hintText:
                                  'Tia Lúcia\nJoão Pedro\nMarina do trabalho',
                              alignLabelWithHint: true,
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 8),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              [
                                if (saved > 0) '$saved já salvos',
                                all.length == 1
                                    ? '1 nome'
                                    : '${all.length} nomes',
                                if (repeated > 0)
                                  repeated == 1
                                      ? '1 repetido'
                                      : '$repeated repetidos',
                                if (long > 0) 'há nomes longos demais',
                              ].join(' · '),
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(height: 16),
                          if (options.length > 1)
                            MomentPicker(
                              moments: options,
                              selected:
                                  moments ?? options.map((m) => m.id).toSet(),
                              onChanged: (v) => setState(() => moments = v),
                            ),
                          TextField(
                            controller: group,
                            maxLength: 60,
                            enabled: !sending,
                            decoration: const InputDecoration(
                              labelText: 'Grupo (opcional)',
                              helperText: 'Vale para todos os nomes acima.',
                              counterText: '',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
