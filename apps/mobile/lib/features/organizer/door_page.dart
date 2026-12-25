import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/components.dart';
import '../experiences/domain/experience_issue.dart';
import '../experiences/presentation/widgets/experience_widgets.dart';
import '../participation/participation_repository.dart';
import '../participation/participation_store.dart';
import 'door_model.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// Used standing up, with a line waiting: search, one tap, next person.
class DoorPage extends ConsumerStatefulWidget {
  const DoorPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<DoorPage> createState() => _DoorPageState();
}

class _DoorPageState extends OrganizerState<DoorPage> {
  late final base = '${eventApi(widget.id)}/door';
  final search = TextEditingController();
  Timer? _typing, _refresh;
  String status = '';
  bool chosen = false;
  String? moment;

  /// Taps are sent one after the other, so a quick second tap is never lost.
  Future<void> _queue = Future.value();
  final sending = <String>{};
  ParticipationStore get summary => store('$base/summary');
  ParticipationStore get list => store(base);
  @override
  List<String> get paths => ['$base/summary', base];

  @override
  void initState() {
    super.initState();
    // Other people may be receiving guests at the same time.
    _refresh = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && summary.document != null && sending.isEmpty) {
        summary.load();
      }
    });
  }

  @override
  Future<void> reload() async {
    list.wake();
    await summary.resume();
    if (!mounted) return;
    final totals = DoorTotals.of(summary.document);
    if (totals == null) return;
    if (!chosen) moment = totals.now.id;
    await _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _refresh?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> _load() {
    _typing?.cancel();
    final text = search.text.trim();
    return list.select({
      'limit': 50,
      'moment_id': ?moment,
      if (status.isNotEmpty) 'status': status,
      if (text.isNotEmpty) 'search': text,
    });
  }

  /// Every change answers with the entry as it is now; the totals follow it.
  void _apply(ParticipationStore target, Map<String, dynamic>? answer) {
    final json = answer?['entry'];
    if (json is! Map<String, dynamic>) return;
    final before = list.rows.where((r) => r['id'] == json['id']).firstOrNull;
    list.replace(json);
    final totals = target.document?['moments'];
    if (before == null || totals is! List) return;
    final a = DoorEntry.fromJson(before), b = DoorEntry.fromJson(json);
    int arrived(DoorEntry e) =>
        e.people.where((p) => p.arrivedAt != null).length;
    int waiting(DoorEntry e) => e.people.where((p) => p.waiting).length;
    for (final m in totals.cast<Map<String, dynamic>>()) {
      if (m['moment_id'] != moment) continue;
      m['arrived'] = (m['arrived'] as int) + arrived(b) - arrived(a);
      m['waiting'] = (m['waiting'] as int) + waiting(b) - waiting(a);
      m['invited'] = (m['invited'] as int) + b.people.length - a.people.length;
    }
    setState(() {});
  }

  Future<void> _send(
    Set<String> ids,
    String endpoint,
    Map<String, dynamic> body,
    void Function(Map<String, dynamic> answer) done,
  ) async {
    if (ids.any(sending.contains)) return;
    setState(() => sending.addAll(ids));
    final target = summary, part = moment;
    final turn = _queue.then((_) async {
      final ok = await run(
        target,
        'POST',
        '$base/$endpoint',
        body: {'moment_id': ?part, ...body},
        reload: false,
      );
      if (!mounted) return;
      final answer = target.result;
      if (ok && answer != null && part == moment) {
        HapticFeedback.mediumImpact();
        _apply(target, answer);
        // A search sent before this mark would bring the person back as absent.
        if (list.loading) unawaited(_load());
        done(answer);
      }
    });
    _queue = turn.catchError((_) {});
    await _queue;
    if (mounted) setState(() => sending.removeAll(ids));
  }

  Future<void> _arrive(
    DoorEntry entry,
    List<DoorPerson> people, {
    List<Map<String, dynamic>> companions = const [],
  }) => _send(
    {for (final p in people) p.id, if (companions.isNotEmpty) entry.id},
    'arrivals',
    entry.account
        ? {'user_id': entry.id}
        : {
            'party_id': entry.id,
            if (people.isNotEmpty) 'guest_ids': [for (final p in people) p.id],
            if (companions.isNotEmpty) 'companions': companions,
          },
    (answer) {
      final already = (answer['already'] as List).cast<String>();
      if (already.isEmpty) return;
      final now = DoorEntry.fromJson(answer['entry'] as Map<String, dynamic>);
      final zone = _current?.timezone;
      final names = now.people.where((p) => already.contains(p.id)).toList();
      say(
        names.length == 1
            ? '${names.single.name} já tinha entrado às ${hourLabel(names.single.arrivedAt!, zone)}.'
            : '${joinNames(names.map((p) => p.name))} já tinham entrado.',
      );
    },
  );

  Future<void> _undo(DoorEntry entry, DoorPerson person) async {
    final yes = await confirmExperienceAction(
      context,
      title: 'Desfazer a entrada?',
      message: '${person.name} volta a aparecer como quem ainda não chegou.',
      action: 'Desfazer entrada',
    );
    if (!yes || !mounted) return;
    await _send(
      {person.id},
      'arrivals/undo',
      {entry.account ? 'user_id' : 'guest_id': person.id},
      (_) => say('Entrada desfeita.'),
    );
  }

  Future<void> _companion(DoorEntry entry) async {
    final added = await showFlowSheet<Map<String, dynamic>>(
      context,
      _CompanionSheet(entry),
    );
    if (added == null || !mounted) return;
    await _arrive(entry, const [], companions: [added]);
  }

  Future<void> _code() async {
    final target = summary;
    await showFlowSheet<void>(
      context,
      _CodeSheet((code) async {
        final ok = await target.command(
          'POST',
          '${eventApi(widget.id)}/check-ins/validate',
          body: {'code': code},
          keyed: true,
          reload: false,
        );
        if (!mounted) return 'Abra a portaria de novo.';
        if (!ok) {
          return target.issue is AuthIssue &&
                  (target.issue as AuthIssue).code == 'checkin_unavailable'
              ? 'O código só vale a partir de 30 minutos antes do início, para quem confirmou presença.'
              : target.issue == null
              ? organizerMessage(null)
              : participationMessage(target.issue);
        }
        final name = target.result?['display_name'];
        say(
          name is String && name.isNotEmpty
              ? '$name entrou.'
              : 'Entrada confirmada.',
        );
        unawaited(summary.load());
        unawaited(_load());
        return null;
      }),
    );
  }

  DoorMoment? get _current {
    final totals = DoorTotals.of(summary.document);
    return totals?.moments.where((m) => m.id == moment).firstOrNull ??
        totals?.moments.first;
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return OrganizerScaffold(
      title: 'Portaria',
      loadingMessage: 'Abrindo a portaria…',
      main: summary,
      stores: [summary, list],
      onRefresh: reload,
      actions: [
        ListenableBuilder(
          listenable: summary,
          builder: (context, _) =>
              DoorTotals.of(summary.document)?.canMark == true
              ? Tooltip(
                  message: 'Conferir código',
                  child: TextButton.icon(
                    onPressed: _code,
                    icon: const Icon(Icons.pin_outlined),
                    label: const Text('Código'),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
      pinned: (context) => TextField(
        controller: search,
        maxLength: 60,
        autocorrect: false,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          labelText: 'Quem chegou?',
          hintText: 'Nome, família ou @',
          counterText: '',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Limpar busca',
                  onPressed: () {
                    setState(search.clear);
                    _load();
                  },
                  icon: const Icon(Icons.close),
                ),
        ),
        onChanged: (_) {
          setState(() {});
          _typing?.cancel();
          _typing = Timer(const Duration(milliseconds: 350), _load);
        },
      ),
      children: (context) {
        final totals = DoorTotals.of(summary.document)!;
        final current = _current!;
        final theme = Theme.of(context);
        final notice = doorNotice(current, totals.asOf);
        final entries = [for (final r in list.rows) DoorEntry.fromJson(r)];
        final text = search.text.trim();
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
                      onSelected: (_) {
                        setState(() {
                          chosen = true;
                          moment = m.id;
                        });
                        _load();
                      },
                    ),
                ],
              ),
            ),
          _Progress(current),
          if (notice != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.schedule,
                    size: 20,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(notice)),
                ],
              ),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              for (final e in {
                '': 'Todos',
                'WAITING': 'Faltam chegar',
                'ARRIVED': 'Já entraram',
              }.entries)
                ChoiceChip(
                  label: Text(e.value),
                  selected: status == e.key,
                  onSelected: (_) {
                    setState(() => status = e.key);
                    _load();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (list.issue != null)
            FlowStateView(
              kind: FlowViewState.error,
              message: organizerMessage(list.issue),
              onRetry: _load,
            )
          else if (entries.isEmpty && !list.loading) ...[
            FlowStateView(
              kind: FlowViewState.empty,
              message: text.isNotEmpty
                  ? 'Ninguém com “$text” neste momento do evento.'
                  : switch (status) {
                      'WAITING' => 'Todos que confirmaram já entraram.',
                      'ARRIVED' => 'Ninguém entrou ainda.',
                      _ => 'Ainda não há ninguém na lista.',
                    },
            ),
            if (totals.canEdit && status.isEmpty)
              Center(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      context.push('/experiences/${widget.id}/guests/new'),
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('Colocar na lista'),
                ),
              ),
          ],
          for (final e in entries)
            _card(context, e, current, totals.canMark && current.open),
          if (list.cursor != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton(
                onPressed: list.moreLoading
                    ? null
                    : () => list.load(more: true),
                child: Text(
                  list.moreLoading ? 'Carregando…' : 'Mostrar mais nomes',
                ),
              ),
            ),
        ];
      },
    );
  }

  Widget _card(
    BuildContext context,
    DoorEntry entry,
    DoorMoment current,
    bool active,
  ) {
    final theme = Theme.of(context);
    final single =
        entry.people.length == 1 && entry.people.single.name == entry.label;
    final together = entry.together;
    final details = [
      if (entry.handle != null) '@${entry.handle}',
      if (entry.group.isNotEmpty) entry.group,
      if (entry.openSeats > 0) seatsLabel(entry.openSeats),
    ].join(' · ');
    return Card(
      key: ValueKey(entry.id),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!single)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(entry.label, style: theme.textTheme.titleMedium),
              ),
            if (details.isNotEmpty && !single)
              Text(details, style: theme.textTheme.bodySmall),
            for (final p in entry.people)
              _Person(
                person: p,
                zone: current.timezone,
                details: single ? details : '',
                strong: single,
                sending: sending.contains(p.id),
                onArrive: active && !p.blocked
                    ? () => _arrive(entry, [p])
                    : null,
                onUndo: active ? () => _undo(entry, p) : null,
              ),
            if (active && (together.length > 1 || entry.openSeats > 0))
              Wrap(
                spacing: 8,
                children: [
                  if (together.length > 1)
                    FilledButton.tonalIcon(
                      onPressed: together.any((p) => sending.contains(p.id))
                          ? null
                          : () => _arrive(entry, together),
                      icon: const Icon(Icons.groups_outlined),
                      label: Text('Entraram os ${together.length}'),
                    ),
                  if (entry.openSeats > 0)
                    TextButton.icon(
                      onPressed: sending.contains(entry.id)
                          ? null
                          : () => _companion(entry),
                      icon: const Icon(Icons.person_add_alt),
                      label: const Text('Veio mais alguém'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.moment);
  final DoorMoment moment;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = moment.arrived + moment.waiting;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MergeSemantics(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: 8,
            children: [
              Text(
                '${moment.arrived}',
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  moment.arrived == 1 ? 'pessoa entrou' : 'pessoas entraram',
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        ExcludeSemantics(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : moment.arrived / total,
              minHeight: 10,
              backgroundColor: theme.colorScheme.outlineVariant,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          moment.expected == 0
              ? '${people(moment.invited)} na lista, ninguém confirmou ainda'
              : moment.waiting == 0
              ? 'Todos que confirmaram já entraram'
              : moment.waiting == 1
              ? 'Falta chegar 1 pessoa que confirmou'
              : 'Faltam chegar ${moment.waiting} pessoas que confirmaram',
        ),
      ],
    );
  }
}

class _Person extends StatelessWidget {
  const _Person({
    required this.person,
    required this.zone,
    required this.details,
    required this.strong,
    required this.sending,
    required this.onArrive,
    required this.onUndo,
  });
  final DoorPerson person;
  final String? zone;
  final String details;
  final bool strong, sending;
  final VoidCallback? onArrive, onUndo;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inside = person.arrivedAt != null;
    final warn = person.blocked || !inside && person.answer == 'DECLINED';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  person.child ? '${person.name} (criança)' : person.name,
                  style: strong
                      ? theme.textTheme.titleMedium
                      : theme.textTheme.bodyLarge,
                ),
                Text(
                  [
                    personStatus(person, zone),
                    if (details.isNotEmpty) details,
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: inside
                        ? theme.colorScheme.primary
                        : warn
                        ? theme.colorScheme.error
                        : null,
                    fontWeight: inside ? FontWeight.w600 : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (sending)
            const SizedBox(
              width: 48,
              height: 48,
              child: Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  semanticsLabel: 'Salvando',
                ),
              ),
            )
          else if (inside)
            onUndo == null
                ? Icon(Icons.check_circle, color: theme.colorScheme.primary)
                : IconButton(
                    tooltip: 'Desfazer a entrada de ${person.name}',
                    onPressed: onUndo,
                    icon: Icon(
                      Icons.check_circle,
                      color: theme.colorScheme.primary,
                    ),
                  )
          else if (onArrive != null)
            Semantics(
              container: true,
              label: 'Marcar entrada de ${person.name}',
              button: true,
              excludeSemantics: true,
              onTap: onArrive,
              child: FilledButton(
                onPressed: onArrive,
                child: const Text('Entrou'),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompanionSheet extends StatefulWidget {
  const _CompanionSheet(this.entry);
  final DoorEntry entry;
  @override
  State<_CompanionSheet> createState() => _CompanionSheetState();
}

class _CompanionSheetState extends State<_CompanionSheet> {
  final name = TextEditingController();
  bool child = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, {
    'name': name.text.trim(),
    'age_group': child ? 'CHILD' : 'ADULT',
  });

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Quem mais veio?', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(
        '${widget.entry.label} ainda tem ${seatsLabel(widget.entry.openSeats)}.',
      ),
      const SizedBox(height: 16),
      TextField(
        controller: name,
        autofocus: true,
        maxLength: 120,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(labelText: 'Nome', counterText: ''),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => name.text.trim().isEmpty ? null : _done(),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          label: const Text('É criança'),
          selected: child,
          onSelected: (v) => setState(() => child = v),
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: name.text.trim().isEmpty ? null : _done,
        child: const Text('Marcar entrada'),
      ),
    ],
  );
}

/// The code shown by a participant with an account. Null closes the sheet.
class _CodeSheet extends StatefulWidget {
  const _CodeSheet(this.validate);
  final Future<String?> Function(String code) validate;
  @override
  State<_CodeSheet> createState() => _CodeSheetState();
}

class _CodeSheetState extends State<_CodeSheet> with WidgetsBindingObserver {
  final code = TextEditingController();
  String? problem;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) code.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    code.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    setState(() {
      busy = true;
      problem = null;
    });
    final issue = await widget.validate(code.text.trim());
    if (!mounted) return;
    if (issue == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        busy = false;
        problem = issue;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Código de quem chegou',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 4),
      const Text('Quem tem conta mostra o código em Meu check-in.'),
      const SizedBox(height: 16),
      TextField(
        controller: code,
        autofocus: true,
        maxLength: 19,
        autocorrect: false,
        enableSuggestions: false,
        enabled: !busy,
        textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(
          labelText: 'Código',
          helperText: '16 caracteres, com ou sem hífens',
          errorText: problem,
          errorMaxLines: 4,
          counterText: '',
        ),
        onChanged: (_) => setState(() => problem = null),
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: busy || code.text.trim().isEmpty ? null : _check,
        child: Text(busy ? 'Conferindo…' : 'Confirmar entrada'),
      ),
    ],
  );
}
