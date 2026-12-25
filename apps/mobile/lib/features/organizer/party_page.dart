import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/environment.dart';
import '../../design/components.dart';
import '../experiences/data/experiences_repository.dart';
import '../experiences/presentation/widgets/experience_widgets.dart';
import '../participation/participation_repository.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// Opens another app with the message ready; replaced by tests.
final inviteLauncherProvider = Provider<Future<bool> Function(Uri)>(
  (ref) => (uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  },
);

class PartyPage extends ConsumerStatefulWidget {
  const PartyPage(this.id, this.partyId, {super.key});
  final String id, partyId;
  @override
  ConsumerState<PartyPage> createState() => _PartyPageState();
}

class _PartyPageState extends OrganizerState<PartyPage> {
  late final base = '${eventApi(widget.id)}/guest-list';
  late final path = '$base/parties/${widget.partyId}';
  bool sending = false;
  ParticipationStore get summary => store('$base/summary');
  ParticipationStore get details => store(path);
  @override
  List<String> get paths => ['$base/summary', path];

  /// The credential is read only when needed and never kept in the page.
  Future<void> _share(Party party, String how) async {
    if (sending) return;
    setState(() => sending = true);
    final access = details.access;
    final generation = access.generation;
    try {
      final link = await ref
          .read(participationRepositoryProvider)
          .request('GET', '$path/link');
      if (!mounted || generation != access.generation) return;
      final url = _address(link);
      if (url == null) {
        say('O endereço público dos convites ainda não foi configurado.');
        return;
      }
      final launch = ref.read(inviteLauncherProvider);
      if (how == 'preview') {
        if (!await launch(Uri.parse(url))) {
          say('Não foi possível abrir o convite.');
        }
        return;
      }
      final event = await ref
          .read(experiencesRepositoryProvider)
          .get(widget.id);
      if (!mounted || generation != access.generation) return;
      final text = inviteText(
        title: event.displayTitle,
        party: party,
        url: url,
      );
      final phone = party.phone?.replaceAll(RegExp(r'\D'), '') ?? '';
      final body = Uri.encodeComponent(text);
      final target = switch (how) {
        // The app scheme keeps the invitation out of any web address.
        'whatsapp' => Uri.parse(
          'whatsapp://send?${phone.isEmpty ? '' : 'phone=$phone&'}text=$body',
        ),
        'email' => Uri.parse(
          'mailto:${party.email}?subject=${Uri.encodeComponent('Convite: ${event.displayTitle}')}&body=$body',
        ),
        _ => null,
      };
      if (target != null && await launch(target)) return;
      await Clipboard.setData(ClipboardData(text: text));
      say(switch (how) {
        'whatsapp' =>
          'Não encontrei o WhatsApp neste aparelho. O convite foi copiado.',
        'email' => 'Não encontrei um app de e-mail. O convite foi copiado.',
        _ => 'Convite copiado. Cole onde quiser enviar.',
      });
    } catch (e) {
      say(organizerMessage(e));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  String? _address(Map<String, dynamic> link) {
    if (link['url'] case final String url) return url;
    final environment = ref.read(environmentProvider);
    // Same origin that serves the page; production needs the public address.
    return environment.name == 'production'
        ? null
        : '${environment.apiBaseUrl}convite#${link['token']}';
  }

  Future<void> _answer(Party party, Guest guest, ListTotals totals) async {
    final moments = totals.moments
        .where((m) => party.momentIds.contains(m.id))
        .toList();
    final chosen = await showFlowSheet<Map<String, String>>(
      context,
      _AnswerForm(guest, moments),
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    final ok = await run(
      details,
      'POST',
      '$path/replies',
      body: {
        'guests': [
          {
            'id': guest.id,
            'answers': [
              for (final e in chosen.entries)
                {'moment_id': e.key, 'answer': e.value},
            ],
          },
        ],
      },
      done: 'Resposta de ${guest.name} registrada.',
    );
    if (ok) await summary.load();
  }

  Future<void> _menu(Party party, String action) async {
    if (action == 'preview') return _share(party, action);
    if (action == 'edit') {
      context.push('/experiences/${widget.id}/guests/${party.id}/edit');
      return;
    }
    final remove = action == 'remove';
    final yes = await confirmExperienceAction(
      context,
      title: remove ? 'Remover este convite?' : 'Trocar o link?',
      message: remove
          ? 'Os nomes, contatos e respostas de ${party.label} são apagados e o link deixa de funcionar. Não dá para desfazer.'
          : 'O link que você já enviou para ${party.label} deixa de funcionar. Depois da troca, envie o convite de novo.',
      action: remove ? 'Remover convite' : 'Trocar link',
    );
    if (!yes || !mounted) return;
    final ok = await run(
      details,
      'POST',
      remove ? '$path/remove' : '$path/link/rotate',
      reload: !remove,
      done: remove
          ? 'Convite removido.'
          : 'Link trocado. Envie o convite de novo.',
    );
    if (ok && remove && mounted && context.canPop()) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return ListenableBuilder(
      listenable: Listenable.merge([summary, details]),
      builder: (context, _) {
        final totals = ListTotals.of(summary.document);
        final party = details.document == null
            ? null
            : Party.fromJson(details.document!);
        return OrganizerScaffold(
          title: 'Convite',
          loadingMessage: 'Abrindo o convite…',
          main: totals == null ? summary : details,
          stores: [summary, details],
          onRefresh: reload,
          actions: [
            if (party != null &&
                totals != null &&
                totals.role != 'DOOR' &&
                totals.role != 'VIEWER')
              PopupMenuButton<String>(
                tooltip: 'Mais ações do convite',
                enabled: !details.busy,
                onSelected: (a) => _menu(party, a),
                itemBuilder: (_) => [
                  if (totals.canEdit)
                    const PopupMenuItem(
                      value: 'edit',
                      child: Text('Editar convite'),
                    ),
                  if (totals.canSend) ...[
                    const PopupMenuItem(
                      value: 'preview',
                      child: Text('Ver como convidado'),
                    ),
                    const PopupMenuItem(
                      value: 'rotate',
                      child: Text('Trocar o link'),
                    ),
                  ],
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text('Remover convite'),
                  ),
                ],
              ),
          ],
          children: (context) => _content(context, party!, totals!),
        );
      },
    );
  }

  List<Widget> _content(BuildContext context, Party p, ListTotals totals) {
    final theme = Theme.of(context);
    final moments = totals.moments
        .where((m) => p.momentIds.contains(m.id))
        .toList();
    final contact = [?p.phone, ?p.email];
    return [
      Text(p.label, style: theme.textTheme.headlineSmall),
      const SizedBox(height: 4),
      Text(
        [
          if (p.group.isNotEmpty) p.group,
          people(p.guests.length),
          if (p.openSeats > 0) seatsLabel(p.openSeats),
        ].join(' · '),
      ),
      if (contact.isNotEmpty) Text(contact.join(' · ')),
      if (p.respondBy case final date?)
        Text('Responder até ${dayLabel(date.toLocal())}'),
      const SizedBox(height: 20),
      if (totals.canSend) ...[
        FilledButton.icon(
          onPressed: sending ? null : () => _share(p, 'whatsapp'),
          icon: const Icon(Icons.send_outlined),
          label: const Text('Enviar pelo WhatsApp'),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: sending ? null : () => _share(p, 'copy'),
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copiar convite'),
            ),
            if (p.email != null)
              OutlinedButton.icon(
                onPressed: sending ? null : () => _share(p, 'email'),
                icon: const Icon(Icons.mail_outline),
                label: const Text('Enviar por e-mail'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'O link é só deste convite: quem abrir responde por ${p.label}. Você confere a mensagem antes de enviar.',
          style: theme.textTheme.bodySmall,
        ),
      ] else if (totals.canEdit)
        const _Notice('Publique o evento para poder enviar este convite.'),
      const SizedBox(height: 24),
      Text(
        p.guests.length == 1 ? 'Resposta' : 'Respostas',
        style: theme.textTheme.titleLarge,
      ),
      for (final g in p.guests)
        Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g.name, style: theme.textTheme.titleMedium),
                      if (g.child || g.companion || g.linked)
                        Text(
                          [
                            if (g.child) 'Criança',
                            if (g.companion) 'Acompanhante',
                            if (g.linked) 'Tem conta no Flow',
                          ].join(' · '),
                          style: theme.textTheme.bodySmall,
                        ),
                      const SizedBox(height: 6),
                      for (final m in moments)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: AnswerLine(
                            g.replies[m.id]?.answer,
                            text: [
                              if (moments.length > 1) '${m.title}:',
                              moments.length > 1
                                  ? answerLabel(g.replies[m.id]?.answer)
                                        .toLowerCase()
                                  : answerLabel(g.replies[m.id]?.answer),
                              if (g.replies[m.id]?.reconfirm == true)
                                '(confirmar de novo)'
                              else if (g.replies[m.id]?.byTeam == true)
                                '(anotado pela equipe)',
                            ].join(' '),
                          ),
                        ),
                    ],
                  ),
                ),
                if (totals.canEdit)
                  TextButton(
                    onPressed: details.busy
                        ? null
                        : () => _answer(p, g, totals),
                    child: Semantics(
                      label: 'Anotar resposta de ${g.name}',
                      excludeSemantics: true,
                      child: const Text('Anotar'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      if (p.openSeats > 0)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Quem abrir o link pode incluir mais ${people(p.openSeats)}.',
            style: theme.textTheme.bodySmall,
          ),
        ),
    ];
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => FlowCard(
    child: Row(
      children: [
        Icon(Icons.info_outline, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// Answer received by phone or in person, one choice per moment.
class _AnswerForm extends StatefulWidget {
  const _AnswerForm(this.guest, this.moments);
  final Guest guest;
  final List<MomentTotals> moments;
  @override
  State<_AnswerForm> createState() => _AnswerFormState();
}

class _AnswerFormState extends State<_AnswerForm> {
  late final chosen = <String, String>{
    for (final m in widget.moments) m.id: ?widget.guest.replies[m.id]?.answer,
  };
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'O que ${widget.guest.name} respondeu?',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 16),
      for (final m in widget.moments) ...[
        if (widget.moments.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              m.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            for (final a in answers.whereType<String>())
              ChoiceChip(
                label: Text(answerLabel(a)),
                selected: chosen[m.id] == a,
                onSelected: (_) => setState(() => chosen[m.id] = a),
              ),
          ],
        ),
        const SizedBox(height: 16),
      ],
      FilledButton(
        onPressed: chosen.isEmpty ? null : () => Navigator.pop(context, chosen),
        child: const Text('Salvar resposta'),
      ),
    ],
  );
}
