import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../experiences/presentation/widgets/experience_widgets.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// Parts of the event with their own time and place, as ceremony and party.
class MomentsPage extends ConsumerStatefulWidget {
  const MomentsPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<MomentsPage> createState() => _MomentsPageState();
}

class _MomentsPageState extends OrganizerState<MomentsPage> {
  late final base = '${eventApi(widget.id)}/moments';
  late final totals = '${eventApi(widget.id)}/guest-list/summary';
  ParticipationStore get moments => store(base);
  @override
  List<String> get paths => [totals, base];

  Future<void> _edit(List<EventMoment> all, [EventMoment? current]) async {
    final body = await showFlowSheet<Map<String, dynamic>>(
      context,
      _MomentForm(current: current, zone: all.firstOrNull?.timezone),
    );
    if (body == null || !mounted) return;
    final start = body['starts_at'] as String?;
    await run(
      moments,
      current == null ? 'POST' : 'PUT',
      current == null ? base : '$base/${current.id}',
      etag: current == null ? null : '"${current.version}"',
      body: {
        ...body,
        'position':
            current?.position ??
            positionFor(start == null ? null : DateTime.parse(start), all),
      },
      done: current == null ? 'Momento criado.' : 'Momento atualizado.',
    );
  }

  Future<void> _remove(EventMoment m) async {
    final yes = await confirmExperienceAction(
      context,
      title: 'Remover ${m.title}?',
      message: 'As respostas dadas para este momento são apagadas. Não dá para desfazer.',
      action: 'Remover momento',
    );
    if (yes && mounted) {
      await run(
        moments,
        'POST',
        '$base/${m.id}/remove',
        done: 'Momento removido.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    final summary = store(totals);
    List<EventMoment> all() => [
      for (final r in moments.rows) EventMoment.fromJson(r),
    ];
    bool can() {
      final t = ListTotals.of(summary.document);
      return t != null && t.canPlan && t.canEdit;
    }

    return OrganizerScaffold(
      title: 'Programação',
      loadingMessage: 'Abrindo a programação…',
      main: moments,
      stores: [moments, summary],
      onRefresh: reload,
      fab: () => can()
          ? FloatingActionButton.extended(
              heroTag: null,
              onPressed: moments.busy ? null : () => _edit(all()),
              icon: const Icon(Icons.add),
              label: const Text('Novo momento'),
            )
          : null,
      children: (context) => [
        const Text(
          'Divida o evento quando ele tem partes em horários ou lugares diferentes, como cerimônia e festa. Cada convite pode valer só para algumas.',
        ),
        const SizedBox(height: 12),
        if (all().isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32),
            child: FlowStateView(
              kind: FlowViewState.empty,
              message: 'Seu evento tem um momento só.\nSe é tudo no mesmo lugar e horário, não precisa mudar nada.',
            ),
          ),
        for (final m in all())
          Card(
            margin: const EdgeInsets.symmetric(vertical: 6),
            child: ListTile(
              contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              title: Text(m.title),
              subtitle: Text(
                [
                  whenLabel(m.startsAt, m.endsAt, m.timezone),
                  if (m.venue.isNotEmpty) m.venue,
                  if (m.main) 'Principal: usa a data e o local do evento',
                ].join('\n'),
              ),
              trailing: !can()
                  ? null
                  : PopupMenuButton<String>(
                      tooltip: 'Ações de ${m.title}',
                      enabled: !moments.busy,
                      onSelected: (a) =>
                          a == 'edit' ? _edit(all(), m) : _remove(m),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'edit',
                          child: Text(m.main ? 'Mudar o nome' : 'Editar'),
                        ),
                        if (!m.main)
                          const PopupMenuItem(
                            value: 'remove',
                            child: Text('Remover'),
                          ),
                      ],
                    ),
            ),
          ),
      ],
    );
  }
}

class _MomentForm extends StatefulWidget {
  const _MomentForm({this.current, this.zone});
  final EventMoment? current;
  final String? zone;
  @override
  State<_MomentForm> createState() => _MomentFormState();
}

class _MomentFormState extends State<_MomentForm> {
  late final title = TextEditingController(text: widget.current?.title);
  late final venue = TextEditingController(text: widget.current?.venue);
  late final address = TextEditingController(text: widget.current?.address);
  late Schedule schedule = Schedule(
    widget.current?.startsAt,
    widget.current?.endsAt,
    widget.current?.timezone ?? widget.zone ?? guessZone(),
  );
  String? warning;
  @override
  void dispose() {
    title.dispose();
    venue.dispose();
    address.dispose();
    super.dispose();
  }

  void _done() {
    final current = widget.current;
    if (current?.main == true) {
      Navigator.pop(context, {'title': title.text.trim()});
      return;
    }
    final samePlace =
        venue.text.trim() == current?.venue &&
        address.text.trim() == current?.address;
    Navigator.pop(context, {
      'title': title.text.trim(),
      'starts_at': schedule.start?.toUtc().toIso8601String(),
      'ends_at': schedule.end?.toUtc().toIso8601String(),
      'timezone': schedule.start == null ? null : schedule.zone,
      'venue_name': venue.text.trim(),
      'address': address.text.trim(),
      // A point from another address would send people to the wrong place.
      'location': samePlace ? current?.location : null,
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        widget.current == null ? 'Novo momento' : 'Editar momento',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 16),
      TextField(
        controller: title,
        maxLength: 120,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Nome',
          hintText: 'Cerimônia, festa, almoço…',
          counterText: '',
        ),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 12),
      if (widget.current?.main == true)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text(
            'A data e o local deste momento são os do evento. Para mudar, volte e toque em “Mudar data ou local”.',
          ),
        )
      else ...[
        ScheduleFields(
          value: schedule,
          onChanged: (v) => setState(() {
            schedule = v;
            warning = null;
          }),
          notice: (v) => setState(() => warning = v),
        ),
        if (warning != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                warning!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        TextField(
          controller: venue,
          maxLength: 160,
          decoration: const InputDecoration(
            labelText: 'Nome do local',
            counterText: '',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: address,
          maxLength: 300,
          decoration: const InputDecoration(
            labelText: 'Endereço',
            helperText: 'Quem recebe o convite abre o mapa por ele.',
            counterText: '',
          ),
        ),
        const SizedBox(height: 16),
      ],
      FilledButton(
        onPressed: title.text.trim().isEmpty ? null : _done,
        child: const Text('Salvar'),
      ),
    ],
  );
}
