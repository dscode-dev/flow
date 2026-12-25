import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/components.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

class GuestListPage extends ConsumerStatefulWidget {
  const GuestListPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<GuestListPage> createState() => _GuestListPageState();
}

class _GuestListPageState extends OrganizerState<GuestListPage> {
  late final base = '${eventApi(widget.id)}/guest-list';
  late final page = '/experiences/${widget.id}/guests';
  final search = TextEditingController();
  Timer? _typing;
  String answer = '', group = '';
  String? moment;
  ParticipationStore get summary => store('$base/summary');
  ParticipationStore get list => store(base);
  @override
  List<String> get paths => ['$base/summary', base];

  @override
  void dispose() {
    _typing?.cancel();
    search.dispose();
    super.dispose();
  }

  void _filter() {
    _typing?.cancel();
    final text = search.text.trim();
    list.select({
      'limit': 50,
      if (answer.isNotEmpty) 'answer': answer,
      if (group.isNotEmpty) 'group': group,
      if (text.isNotEmpty) 'search': text,
    });
  }

  Future<void> _add() async {
    final choice = await showFlowSheet<String>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.person_add_alt),
            title: const Text('Um convite'),
            subtitle: const Text('Uma pessoa, um casal ou uma família'),
            onTap: () => Navigator.pop(context, 'new'),
          ),
          ListTile(
            leading: const Icon(Icons.playlist_add),
            title: const Text('Colar uma lista de nomes'),
            subtitle: const Text('Um nome por linha, um convite para cada'),
            onTap: () => Navigator.pop(context, 'names'),
          ),
        ],
      ),
    );
    if (choice != null && mounted) context.push('$page/$choice');
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return OrganizerScaffold(
      title: 'Convidados',
      loadingMessage: 'Abrindo a lista…',
      main: summary,
      stores: [summary, list],
      onRefresh: reload,
      fab: () => ListTotals.of(summary.document)?.canEdit == true
          ? FloatingActionButton.extended(
              heroTag: null,
              onPressed: _add,
              icon: const Icon(Icons.person_add_alt),
              label: const Text('Adicionar'),
            )
          : null,
      children: (context) {
        final totals = ListTotals.of(summary.document)!;
        final theme = Theme.of(context);
        if (totals.parties == 0) {
          return [
            const SizedBox(height: 48),
            FlowStateView(
              kind: FlowViewState.empty,
              message: totals.canEdit
                  ? 'Sua lista começa com um nome.\nQuem você convidar responde por um link, sem criar conta.'
                  : 'Ainda não há convidados na lista.',
            ),
          ];
        }
        final current =
            totals.moments.where((m) => m.id == moment).firstOrNull ??
            totals.moments.first;
        final parties = [for (final r in list.rows) Party.fromJson(r)];
        final filtering =
            answer.isNotEmpty || group.isNotEmpty || search.text.isNotEmpty;
        return [
          if (totals.moments.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final m in totals.moments)
                    ChoiceChip(
                      label: Text(m.title),
                      selected: m.id == current.id,
                      onSelected: (_) => setState(() => moment = m.id),
                    ),
                ],
              ),
            ),
          AnswerTotals(current),
          const SizedBox(height: 12),
          Text(
            [
              totals.parties == 1 ? '1 convite' : '${totals.parties} convites',
              people(totals.guests),
              if (totals.children > 0)
                totals.children == 1
                    ? '1 criança'
                    : '${totals.children} crianças',
              if (totals.capacity case final n?)
                '${totals.occupied} de $n lugares ocupados',
            ].join(' · '),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: search,
            maxLength: 60,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: 'Buscar pelo nome',
              counterText: '',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Limpar busca',
                      onPressed: () {
                        setState(search.clear);
                        _filter();
                      },
                      icon: const Icon(Icons.close),
                    ),
            ),
            onChanged: (_) {
              setState(() {});
              _typing?.cancel();
              _typing = Timer(const Duration(milliseconds: 350), _filter);
            },
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final e in {
                  '': 'Todos',
                  'PENDING': 'Sem resposta',
                  'GOING': 'Vão',
                  'MAYBE': 'Talvez',
                  'DECLINED': 'Não vão',
                  if (totals.moments.any((m) => m.reconfirm > 0))
                    'RECONFIRM': 'Confirmar de novo',
                }.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(e.value),
                      selected: answer == e.key,
                      onSelected: (_) {
                        setState(() => answer = e.key);
                        _filter();
                      },
                    ),
                  ),
              ],
            ),
          ),
          if (totals.groups.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final g in totals.groups)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(g),
                        selected: group == g,
                        onSelected: (on) {
                          setState(() => group = on ? g : '');
                          _filter();
                        },
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (list.issue != null)
            FlowStateView(
              kind: FlowViewState.error,
              message: organizerMessage(list.issue),
              onRetry: () => list.load(),
            )
          else if (parties.isEmpty && !list.loading)
            FlowStateView(
              kind: FlowViewState.empty,
              message: filtering
                  ? 'Ninguém encontrado com esse filtro.'
                  : 'Nenhum convite para mostrar.',
            ),
          for (final p in parties) _card(context, p, totals),
          if (list.cursor != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                onPressed: list.moreLoading
                    ? null
                    : () => list.load(more: true),
                child: Text(
                  list.moreLoading ? 'Carregando…' : 'Mostrar mais convites',
                ),
              ),
            ),
        ];
      },
    );
  }

  Widget _card(BuildContext context, Party p, ListTotals totals) {
    final theme = Theme.of(context);
    final covered = totals.moments
        .where((m) => p.momentIds.contains(m.id))
        .toList();
    String? tone(MomentTotals m) {
      final all = {for (final g in p.guests) g.replies[m.id]?.answer};
      return all.length == 1
          ? all.single
          : all.contains('GOING')
          ? 'GOING'
          : null;
    }

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('$page/${p.id}'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.label, style: theme.textTheme.titleMedium),
                    if (p.guests.length > 1 || p.guests.first.name != p.label)
                      Text(
                        joinNames(p.guests.map((g) => g.name)),
                        style: theme.textTheme.bodyMedium,
                      ),
                    const SizedBox(height: 6),
                    for (final m in covered)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: AnswerLine(
                          tone(m),
                          text: totals.moments.length > 1
                              ? '${m.title}: ${p.status(m.id).toLowerCase()}'
                              : p.status(m.id),
                        ),
                      ),
                    if (p.reconfirm)
                      Text(
                        'Precisa confirmar de novo',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    if (p.group.isNotEmpty || p.openSeats > 0)
                      Text(
                        [
                          if (p.group.isNotEmpty) p.group,
                          if (p.openSeats > 0) seatsLabel(p.openSeats),
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}
