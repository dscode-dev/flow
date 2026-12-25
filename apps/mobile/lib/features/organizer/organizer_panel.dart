import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../experiences/domain/experience.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// Entry to everything the organizers do. Whoever is not in the team gets the
/// uniform 404 and sees nothing.
class OrganizerPanel extends ConsumerStatefulWidget {
  const OrganizerPanel(this.event, {super.key, required this.onMoved});
  final Experience event;

  /// Date or place may have changed: the details have to be read again.
  final VoidCallback onMoved;
  @override
  ConsumerState<OrganizerPanel> createState() => _OrganizerPanelState();
}

class _OrganizerPanelState extends OrganizerState<OrganizerPanel> {
  late final path = '${eventApi(widget.event.id)}/guest-list/summary';
  bool _moving = false;
  @override
  List<String> get paths => [path];

  @override
  void didPopNext() {
    if (_moving) {
      _moving = false;
      widget.onMoved();
    } else {
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    final summary = store(path);
    return ListenableBuilder(
      listenable: summary,
      builder: (context, _) {
        final totals = ListTotals.of(summary.document);
        if (totals == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final page = '/experiences/${widget.event.id}';
        final open =
            widget.event.status == ExperienceStatus.published &&
            widget.event.phase != 'ENDED';
        Widget item(IconData icon, String title, String text, String target) =>
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: Icon(icon, color: theme.colorScheme.primary),
              title: Text(title),
              subtitle: Text(text),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                _moving = target == 'reschedule';
                context.push('$page/$target');
              },
            );
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Organização', style: theme.textTheme.titleLarge),
                    if (totals.role != 'OWNER')
                      Text(
                        'Você ajuda: ${roleLabel(totals.role).toLowerCase()}',
                      ),
                    if (totals.moments.isNotEmpty &&
                        totals.moments.first.invited > 0) ...[
                      const SizedBox(height: 12),
                      if (totals.moments.length > 1)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            totals.moments.first.title,
                            style: theme.textTheme.labelLarge,
                          ),
                        ),
                      AnswerTotals(totals.moments.first),
                    ],
                  ],
                ),
              ),
              if (widget.event.status == ExperienceStatus.published)
                item(
                  Icons.how_to_reg_outlined,
                  'Portaria',
                  'Marque quem chegou',
                  'door',
                ),
              item(
                Icons.people_alt_outlined,
                'Convidados',
                totals.parties == 0
                    ? 'Monte a lista e envie os convites'
                    : '${people(totals.guests)} em ${totals.parties == 1 ? '1 convite' : '${totals.parties} convites'}',
                'guests',
              ),
              item(
                Icons.view_agenda_outlined,
                'Programação',
                totals.moments.length > 1
                    ? totals.moments.map((m) => m.title).join(' · ')
                    : 'Cerimônia, festa e outras partes',
                'moments',
              ),
              item(
                Icons.handshake_outlined,
                'Equipe',
                'Quem organiza com você',
                'team',
              ),
              if (totals.canPlan && open)
                item(
                  Icons.edit_calendar_outlined,
                  'Mudar data ou local',
                  'E pedir para confirmarem de novo',
                  'reschedule',
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}
