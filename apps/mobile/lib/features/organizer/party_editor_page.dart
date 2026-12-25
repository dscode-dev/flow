import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/components.dart';
import '../experiences/domain/experience_time.dart';
import '../experiences/presentation/widgets/experience_widgets.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

class _Person {
  _Person({this.id, String name = '', this.child = false})
    : name = TextEditingController(text: name);
  final String? id;
  final TextEditingController name;
  bool child;
}

class PartyEditorPage extends ConsumerStatefulWidget {
  const PartyEditorPage(this.id, {super.key, this.partyId});
  final String id;
  final String? partyId;
  @override
  ConsumerState<PartyEditorPage> createState() => _PartyEditorPageState();
}

/// What was typed belongs to this page: reloading a store never replaces it.
class _PartyEditorPageState extends OrganizerState<PartyEditorPage> {
  late final base = '${eventApi(widget.id)}/guest-list';
  late final path = widget.partyId == null
      ? '$base/parties'
      : '$base/parties/${widget.partyId}';
  final _form = GlobalKey<FormState>();
  final label = TextEditingController(),
      group = TextEditingController(),
      phone = TextEditingController(),
      email = TextEditingController();
  List<_Person> rows = [_Person()];
  int extra = 0;
  DateTime? respondBy;
  Set<String>? moments;
  Party? original;
  bool changed = false, leaving = false;
  ParticipationStore get summary => store('$base/summary');
  ParticipationStore get target => store(path);
  bool get editing => widget.partyId != null;
  @override
  List<String> get paths => ['$base/summary', path];

  /// A creation has nothing to read: its store only sends the new invitation.
  @override
  Future<void> reload() async {
    await summary.resume();
    if (!editing) return;
    if (original != null) return;
    await target.resume();
    final document = target.document;
    if (!mounted || document == null) return;
    final p = Party.fromJson(document);
    setState(() {
      original = p;
      for (final r in rows) {
        r.name.dispose();
      }
      rows = [
        for (final g in p.guests)
          _Person(id: g.id, name: g.name, child: g.child),
      ];
      label.text = p.label == p.guests.first.name ? '' : p.label;
      group.text = p.group;
      phone.text = p.phone ?? '';
      email.text = p.email ?? '';
      extra = p.openSeats;
      respondBy = p.respondBy;
      moments = p.momentIds.toSet();
    });
  }

  @override
  void dispose() {
    for (final c in [label, group, phone, email, ...rows.map((r) => r.name)]) {
      c.dispose();
    }
    super.dispose();
  }

  void _change(VoidCallback fn) => setState(() {
    fn();
    changed = true;
  });

  Future<void> _save({bool another = false}) async {
    if (!(_form.currentState?.validate() ?? false) || target.busy) return;
    final all = ListTotals.of(summary.document)?.moments ?? const [];
    final gone = original?.guests
        .where((g) => !rows.any((r) => r.id == g.id))
        .map((g) => g.name)
        .toList();
    if (gone != null && gone.isNotEmpty) {
      final yes = await confirmExperienceAction(
        context,
        title: 'Tirar ${joinNames(gone)}?',
        message: 'Quem sai do convite perde a resposta já dada. Não dá para desfazer.',
        action: 'Tirar do convite',
      );
      if (!yes || !mounted) return;
    }
    String? text(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    final ok = await run(
      target,
      editing ? 'PUT' : 'POST',
      path,
      etag: original == null ? null : '"${original!.version}"',
      reload: false,
      body: {
        'label': ?text(label),
        'group_label': ?text(group),
        'seats': rows.length + extra,
        'contact_phone': text(phone),
        'contact_email': text(email),
        'respond_by': respondBy?.toUtc().toIso8601String(),
        if (all.isNotEmpty)
          'moment_ids': (moments ?? all.map((m) => m.id).toSet()).toList(),
        'guests': [
          for (final r in rows)
            {
              'id': ?r.id,
              'name': r.name.text.trim(),
              'age_group': r.child ? 'CHILD' : 'ADULT',
            },
        ],
      },
      done: editing ? 'Convite atualizado.' : 'Convite criado.',
    );
    if (!ok || !mounted) return;
    if (another) {
      setState(() {
        for (final r in rows) {
          r.name.dispose();
        }
        rows = [_Person()];
        label.clear();
        phone.clear();
        email.clear();
        extra = 0;
        changed = false; // Group, deadline and moments usually repeat.
      });
      return;
    }
    final canSend = ListTotals.of(summary.document)?.canSend == true;
    final created = target.result?['id'];
    // A new invitation opens ready to be sent.
    _leave(!editing && canSend && created is String ? created : null);
  }

  void _leave([String? created]) {
    setState(() => leaving = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (created != null) {
        context.pushReplacement('/experiences/${widget.id}/guests/$created');
      } else if (context.canPop()) {
        context.pop();
      }
    });
  }

  Future<void> _date() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: respondBy?.toLocal() ?? now.add(const Duration(days: 14)),
      firstDate: respondBy != null && respondBy!.toLocal().isBefore(now)
          ? respondBy!.toLocal()
          : now,
      lastDate: DateTime(now.year + 5),
    );
    if (date == null || !mounted) return;
    ExperienceTime.initialize();
    // The whole chosen day still counts.
    _change(
      () => respondBy = DateTime(date.year, date.month, date.day, 23, 59),
    );
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return PopScope(
      canPop: leaving || !changed,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirmExperienceAction(
              context,
              title: 'Sair sem salvar?',
              message: 'O que você preencheu neste convite será perdido.',
              action: 'Sair sem salvar',
            ) &&
            mounted) {
          _leave();
        }
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([summary, target]),
        builder: (context, _) {
          final waiting = editing && original == null;
          return Scaffold(
            appBar: AppBar(
              title: Text(editing ? 'Editar convite' : 'Novo convite'),
            ),
            bottomNavigationBar: waiting
                ? null
                : FormFooter(
                    children: [
                      FilledButton(
                        onPressed: target.busy ? null : _save,
                        child: Text(
                          target.busy
                              ? 'Salvando…'
                              : editing
                              ? 'Salvar mudanças'
                              : 'Salvar convite',
                        ),
                      ),
                      if (!editing)
                        TextButton(
                          onPressed: target.busy
                              ? null
                              : () => _save(another: true),
                          child: const Text('Salvar e adicionar outro'),
                        ),
                    ],
                  ),
            body: SafeArea(
              child: waiting
                  ? FlowStateView(
                      kind: target.issue == null
                          ? FlowViewState.loading
                          : FlowViewState.error,
                      message: target.issue == null
                          ? 'Abrindo o convite…'
                          : organizerMessage(target.issue),
                      onRetry: target.issue == null ? null : reload,
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: _fields(context),
                      ),
                    ),
            ),
          );
        },
      ),
    );
  }

  Widget _fields(BuildContext context) {
    final theme = Theme.of(context);
    final all = ListTotals.of(summary.document)?.moments ?? const [];
    final busy = target.busy;
    return Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Text('Quem é convidado', style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          for (final (i, r) in rows.indexed) _person(i, r, busy),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy || rows.length + extra >= 50
                  ? null
                  : () => _change(() => rows.add(_Person())),
              icon: const Icon(Icons.add),
              label: const Text('Mais alguém neste convite'),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Acompanhantes', style: theme.textTheme.titleMedium),
                    Text(
                      'Lugares que a pessoa preenche ao responder',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton.outlined(
                tooltip: 'Menos um acompanhante',
                onPressed: busy || extra == 0
                    ? null
                    : () => _change(() => extra--),
                icon: const Icon(Icons.remove),
              ),
              SizedBox(
                width: 40,
                child: Semantics(
                  label: '$extra acompanhantes',
                  excludeSemantics: true,
                  child: Text(
                    '$extra',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
              IconButton.outlined(
                tooltip: 'Mais um acompanhante',
                onPressed: busy || rows.length + extra >= 50
                    ? null
                    : () => _change(() => extra++),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (all.length > 1)
            MomentPicker(
              moments: all,
              selected: moments ?? all.map((m) => m.id).toSet(),
              onChanged: (v) => _change(() => moments = v),
            ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(top: 8, bottom: 8),
            shape: const Border(),
            collapsedShape: const Border(),
            maintainState: true,
            initiallyExpanded: editing,
            title: const Text('Mais detalhes'),
            subtitle: const Text('Contato, prazo e grupo. Tudo opcional.'),
            children: [
              _text(
                label,
                'Nome do convite',
                helper: 'Exemplo: Família Souza. Vazio usa o primeiro nome.',
                max: 120,
              ),
              _text(
                phone,
                'WhatsApp',
                helper: 'Com DDD. Só a equipe vê.',
                max: 40,
                keyboard: TextInputType.phone,
                validator: (v) =>
                    v.isEmpty || v.replaceAll(RegExp(r'\D'), '').length >= 10
                    ? null
                    : 'Inclua o DDD, como 81 99999-0000.',
              ),
              _text(
                email,
                'E-mail',
                helper: 'Só a equipe vê.',
                max: 254,
                keyboard: TextInputType.emailAddress,
                validator: (v) =>
                    v.isEmpty || RegExp(r'^\S+@\S+\.\S+$').hasMatch(v)
                    ? null
                    : 'Confira o e-mail.',
              ),
              _text(
                group,
                'Grupo',
                helper: 'Para filtrar a lista. Exemplo: Trabalho.',
                max: 60,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_available_outlined),
                title: const Text('Responder até'),
                subtitle: Text(
                  respondBy == null
                      ? 'Sem prazo'
                      : dayLabel(respondBy!.toLocal()),
                ),
                trailing: respondBy == null
                    ? null
                    : IconButton(
                        tooltip: 'Tirar o prazo',
                        onPressed: () => _change(() => respondBy = null),
                        icon: const Icon(Icons.close),
                      ),
                onTap: busy ? null : _date,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _person(int i, _Person r, bool busy) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                key: ObjectKey(r),
                controller: r.name,
                autofocus: !editing && i == rows.length - 1,
                enabled: !busy,
                maxLength: 120,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: i == 0 ? 'Nome' : 'Nome da ${i + 1}ª pessoa',
                  counterText: '',
                ),
                onChanged: (_) {
                  if (!changed) _change(() {});
                },
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Escreva o nome.' : null,
              ),
            ),
            if (rows.length > 1)
              IconButton(
                tooltip: 'Tirar ${i + 1}ª pessoa do convite',
                onPressed: busy
                    ? null
                    : () {
                        _change(() => rows.removeAt(i));
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => r.name.dispose(),
                        );
                      },
                icon: const Icon(Icons.close),
              ),
          ],
        ),
        FilterChip(
          label: const Text('É criança'),
          selected: r.child,
          onSelected: busy ? null : (v) => _change(() => r.child = v),
        ),
      ],
    ),
  );

  Widget _text(
    TextEditingController c,
    String title, {
    required String helper,
    required int max,
    TextInputType? keyboard,
    String? Function(String)? validator,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      maxLength: max,
      keyboardType: keyboard,
      autocorrect: keyboard == null,
      enabled: !target.busy,
      decoration: InputDecoration(
        labelText: title,
        helperText: helper,
        counterText: '',
      ),
      onChanged: (_) {
        if (!changed) _change(() {});
      },
      validator: (v) => validator?.call((v ?? '').trim()),
    ),
  );
}
