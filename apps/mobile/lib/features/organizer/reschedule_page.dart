import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/components.dart';
import '../experiences/data/experiences_repository.dart';
import '../experiences/domain/experience.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';
import 'organizer_view.dart';

/// Moves a published event and, if wanted, asks everyone to confirm again.
class ReschedulePage extends ConsumerStatefulWidget {
  const ReschedulePage(this.id, {super.key});
  final String id;
  @override
  ConsumerState<ReschedulePage> createState() => _ReschedulePageState();
}

class _ReschedulePageState extends OrganizerState<ReschedulePage> {
  late final path = '${eventApi(widget.id)}/reschedule';
  final venue = TextEditingController(),
      address = TextEditingController(),
      latitude = TextEditingController(),
      longitude = TextEditingController();
  Experience? event;
  Schedule? schedule;
  Object? failure;
  bool ask = true;
  ParticipationStore get target => store(path);
  @override
  List<String> get paths => [path];

  @override
  Future<void> reload() async {
    if (event != null) return;
    final generation = target.access.generation;
    setState(() => failure = null);
    try {
      final e = await ref.read(experiencesRepositoryProvider).get(widget.id);
      if (!mounted || generation != target.access.generation) return;
      setState(() {
        event = e;
        schedule = Schedule(
          e.input.startsAt,
          e.input.endsAt,
          e.input.timezone ?? guessZone(),
        );
        venue.text = e.input.venueName;
        address.text = e.input.address;
        latitude.text = e.input.location?.latitude.toString() ?? '';
        longitude.text = e.input.location?.longitude.toString() ?? '';
      });
    } catch (e) {
      if (mounted) setState(() => failure = e);
    }
  }

  @override
  void dispose() {
    for (final c in [venue, address, latitude, longitude]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get private => event!.input.visibility == ExperienceVisibility.private;
  bool get placeChanged =>
      venue.text.trim() != event!.input.venueName ||
      address.text.trim() != event!.input.address;

  /// Private events drop a point that belonged to the previous address. The
  /// others appear on the map and need a point.
  GeoPoint? get point {
    if (private) return placeChanged ? null : event!.input.location;
    double? read(TextEditingController c, double limit) {
      final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
      return v == null || !v.isFinite || v.abs() > limit ? null : v;
    }

    final lat = read(latitude, 90), lng = read(longitude, 180);
    return lat == null || lng == null ? null : GeoPoint(lat, lng);
  }

  Future<void> _save() async {
    final s = schedule!, location = point;
    if (!private &&
        (s.start == null || venue.text.trim().length < 2 || location == null)) {
      say('Um evento aberto precisa de data, nome do local e coordenadas.');
      return;
    }
    final ok = await run(
      target,
      'POST',
      path,
      etag: event!.etag,
      keyed: false,
      reload: false,
      body: {
        'starts_at': s.start?.toUtc().toIso8601String(),
        'ends_at': s.end?.toUtc().toIso8601String(),
        'timezone': s.start == null ? event!.input.timezone : s.zone,
        'location': location?.toJson(),
        'venue_name': venue.text.trim(),
        'address': address.text.trim(),
        'ask_reconfirmation': ask,
      },
      done: 'Data e local atualizados.',
    );
    if (ok && mounted && context.canPop()) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    watchStores();
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: target,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('Mudar data ou local')),
        bottomNavigationBar: event == null
            ? null
            : FormFooter(
                children: [
                  FilledButton(
                    onPressed: target.busy ? null : _save,
                    child: Text(target.busy ? 'Salvando…' : 'Salvar mudança'),
                  ),
                ],
              ),
        body: SafeArea(
          child: event == null
              ? FlowStateView(
                  kind: failure == null
                      ? FlowViewState.loading
                      : FlowViewState.error,
                  message: failure == null
                      ? 'Abrindo o evento…'
                      : organizerMessage(failure),
                  onRetry: failure == null ? null : reload,
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                      children: [
                        Text(
                          event!.displayTitle,
                          style: theme.textTheme.titleLarge,
                        ),
                        Text(
                          'Hoje: ${whenLabel(event!.input.startsAt, event!.input.endsAt, event!.input.timezone)}',
                        ),
                        const SizedBox(height: 16),
                        ScheduleFields(
                          value: schedule!,
                          enabled: !target.busy,
                          onChanged: (v) => setState(() => schedule = v),
                          notice: say,
                        ),
                        TextField(
                          controller: venue,
                          maxLength: 160,
                          enabled: !target.busy,
                          decoration: const InputDecoration(
                            labelText: 'Nome do local',
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: address,
                          maxLength: 300,
                          enabled: !target.busy,
                          decoration: const InputDecoration(
                            labelText: 'Endereço',
                            counterText: '',
                          ),
                        ),
                        if (!private) ...[
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              for (final (c, l) in [
                                (latitude, 'Latitude'),
                                (longitude, 'Longitude'),
                              ]) ...[
                                if (c == longitude) const SizedBox(width: 12),
                                Expanded(
                                  child: TextField(
                                    controller: c,
                                    enabled: !target.busy,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                          signed: true,
                                        ),
                                    decoration: InputDecoration(labelText: l),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text(
                              'Se o lugar mudou, mude também as coordenadas: é por elas que o evento aparece no mapa.',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Pedir para confirmarem de novo'),
                          subtitle: const Text(
                            'Quem já respondeu vê a mudança ao abrir o convite. O Flow ainda não avisa sozinho: mande uma mensagem para o grupo.',
                          ),
                          value: ask,
                          onChanged: target.busy
                              ? null
                              : (v) => setState(() => ask = v),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
