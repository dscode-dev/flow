import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/components.dart';
import '../experiences/presentation/widgets/experience_widgets.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

class TeamPage extends ConsumerStatefulWidget {
  const TeamPage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends OrganizerState<TeamPage> {
  late final base = '${eventApi(widget.id)}/team';
  ParticipationStore get team => store(base);
  @override
  List<String> get paths => [base];

  Future<void> _add(bool owner) async {
    final body = await showFlowSheet<Map<String, dynamic>>(
      context,
      _TeamForm(owner: owner),
    );
    if (body == null || !mounted) return;
    await run(
      team,
      'POST',
      base,
      body: body,
      done: 'Chamado enviado. A pessoa aceita em “Minha Agenda”, em Convites.',
    );
  }

  Future<void> _role(Map<String, dynamic> row, bool owner) async {
    final body = await showFlowSheet<Map<String, dynamic>>(
      context,
      _TeamForm(owner: owner, name: _name(row), role: row['role'] as String),
    );
    if (body == null || body['role'] == row['role'] || !mounted) return;
    await run(
      team,
      'POST',
      '$base/${row['user_id']}/role',
      body: body,
      done: 'Papel atualizado.',
    );
  }

  Future<void> _remove(Map<String, dynamic> row, bool me) async {
    final yes = await confirmExperienceAction(
      context,
      title: me ? 'Sair da equipe?' : 'Tirar ${_name(row)} da equipe?',
      message: me
          ? 'Você deixa de ver a lista e de ajudar neste evento. Para voltar, precisa ser chamado de novo.'
          : 'A pessoa perde o acesso à lista na hora. O que ela já fez continua salvo.',
      action: me ? 'Sair' : 'Tirar da equipe',
    );
    if (!yes || !mounted) return;
    final ok = await run(
      team,
      'POST',
      '$base/${row['user_id']}/remove',
      reload: !me,
      done: me ? 'Você saiu da equipe.' : 'Pessoa retirada da equipe.',
    );
    // Panel, list and private draft are no longer available to this person.
    if (ok && me && mounted) context.go('/experiences');
  }

  String _name(Map<String, dynamic> row) {
    final name = row['display_name'] as String? ?? '';
    return name.isEmpty ? 'Pessoa da equipe' : name;
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    return OrganizerScaffold(
      title: 'Equipe',
      loadingMessage: 'Abrindo a equipe…',
      main: team,
      stores: [team],
      onRefresh: reload,
      fab: () {
        final role = team.document?['role'];
        return role == 'OWNER' || role == 'HOST'
            ? FloatingActionButton.extended(
                heroTag: null,
                onPressed: () => _add(role == 'OWNER'),
                icon: const Icon(Icons.group_add_outlined),
                label: const Text('Chamar alguém'),
              )
            : null;
      },
      children: (context) {
        final role = team.document?['role'] as String?;
        final owner = role == 'OWNER';
        final manager = owner || role == 'HOST';
        final me = team.access.ownerId;
        return [
          const Text(
            'Quem ajuda a organizar. Cada pessoa vê e muda só o que o papel dela permite.',
          ),
          const SizedBox(height: 12),
          if (team.rows.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32),
              child: FlowStateView(
                kind: FlowViewState.empty,
                message: 'Só você cuida deste evento por enquanto.',
              ),
            ),
          for (final row in team.rows)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 6),
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                title: Text(
                  row['user_id'] == me ? '${_name(row)} (você)' : _name(row),
                ),
                subtitle: Text(
                  [
                    if (row['handle'] != null) '@${row['handle']}',
                    roleLabel(row['role'] as String?),
                    if (row['state'] == 'INVITED') 'Ainda não aceitou',
                  ].join('\n'),
                ),
                trailing: _actions(row, owner, manager, row['user_id'] == me),
              ),
            ),
        ];
      },
    );
  }

  Widget? _actions(
    Map<String, dynamic> row,
    bool owner,
    bool manager,
    bool me,
  ) {
    // Only who created the event changes someone who organizes together.
    final can = manager && (owner || row['role'] != 'HOST');
    if (!me && !can) return null;
    return PopupMenuButton<String>(
      tooltip: 'Ações de ${_name(row)}',
      enabled: !team.busy,
      onSelected: (a) => a == 'role' ? _role(row, owner) : _remove(row, me),
      itemBuilder: (_) => [
        if (can && !me)
          const PopupMenuItem(value: 'role', child: Text('Mudar o papel')),
        PopupMenuItem(
          value: 'remove',
          child: Text(me ? 'Sair da equipe' : 'Tirar da equipe'),
        ),
      ],
    );
  }
}

class _TeamForm extends StatefulWidget {
  const _TeamForm({required this.owner, this.name, this.role});
  final bool owner;

  /// Present when changing someone who is already in the team.
  final String? name, role;
  @override
  State<_TeamForm> createState() => _TeamFormState();
}

class _TeamFormState extends State<_TeamForm> {
  final handle = TextEditingController();
  late String role = widget.role ?? 'MANAGER';
  @override
  void dispose() {
    handle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        widget.name == null ? 'Chamar para a equipe' : widget.name!,
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 16),
      if (widget.name == null) ...[
        TextField(
          controller: handle,
          autocorrect: false,
          autofocus: true,
          maxLength: 31,
          decoration: const InputDecoration(
            labelText: '@ da pessoa no Flow',
            counterText: '',
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
      ],
      RadioGroup<String>(
        groupValue: role,
        onChanged: (v) => setState(() => role = v ?? role),
        child: Column(
          children: [
            for (final e in teamRoles.entries)
              if (widget.owner || e.key != 'HOST')
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  value: e.key,
                  title: Text(e.value.$1),
                  subtitle: Text(e.value.$2),
                ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: widget.name == null && handle.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, {
                if (widget.name == null) 'handle': handle.text.trim(),
                'role': role,
              }),
        child: Text(widget.name == null ? 'Chamar' : 'Salvar papel'),
      ),
    ],
  );
}

/// Events the account helps with. Hidden while there is none.
class TeamInvites extends ConsumerStatefulWidget {
  const TeamInvites({super.key, this.pendingOnly = false});
  final bool pendingOnly;
  @override
  ConsumerState<TeamInvites> createState() => _TeamInvitesState();
}

class _TeamInvitesState extends OrganizerState<TeamInvites> {
  static const path = 'v1/me/teams';
  ParticipationStore get teams => store(path);
  @override
  List<String> get paths => [path];

  Future<void> _reply(Map<String, dynamic> row, bool accept) => run(
    teams,
    'POST',
    '${eventApi(row['experience_id'] as String)}/team/${accept ? 'accept' : 'decline'}',
    done: accept ? 'Você entrou na equipe.' : 'Chamado recusado.',
  );

  @override
  Widget build(BuildContext context) {
    watchStores();
    return ListenableBuilder(
      listenable: teams,
      builder: (context, _) {
        final rows = teams.rows
            .where(
              (r) =>
                  r['role'] is String &&
                  (!widget.pendingOnly || r['state'] == 'INVITED'),
            )
            .toList();
        if (rows.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Text(
                'Você ajuda a organizar',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final row in rows)
              Card(
                margin: const EdgeInsets.symmetric(vertical: 6),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      title: Text(row['title'] as String? ?? 'Evento'),
                      subtitle: Text(
                        row['state'] == 'INVITED'
                            ? 'Chamaram você: ${roleLabel(row['role'] as String?).toLowerCase()}'
                            : roleLabel(row['role'] as String?),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () =>
                          context.push('/experiences/${row['experience_id']}'),
                    ),
                    if (row['state'] == 'INVITED')
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Wrap(
                          spacing: 8,
                          children: [
                            FilledButton(
                              onPressed: teams.busy
                                  ? null
                                  : () => _reply(row, true),
                              child: const Text('Ajudar'),
                            ),
                            TextButton(
                              onPressed: teams.busy
                                  ? null
                                  : () => _reply(row, false),
                              child: const Text('Agora não'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }
}
