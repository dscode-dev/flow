import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/navigation/router.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../experiences/domain/experience_time.dart';
import '../experiences/presentation/widgets/instant_picker.dart';
import '../participation/participation_store.dart';
import 'organizer_model.dart';

/// Loads the stores of a page, clears them in background and reports commands.
/// Stores are shared by path between stacked pages, so leaving one page never
/// empties the page below it.
abstract class OrganizerState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T>
    with WidgetsBindingObserver
    implements RouteAware {
  RouteObserver<PageRoute<dynamic>>? _pages;
  List<String> get paths;
  ParticipationStore store(String path) =>
      ref.read(organizerStoreProvider(path));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) reload();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic>) {
      final pages = ref.read(pageObserverProvider);
      pages.subscribe(this, route);
      _pages = pages;
    }
  }

  /// Back from another page, whatever happened there.
  @override
  void didPopNext() => reload();
  @override
  void didPush() {}
  @override
  void didPop() {}
  @override
  void didPushNext() {}

  /// Called by build: keeps every store alive while the page exists.
  void watchStores() {
    for (final p in paths) {
      ref.watch(organizerStoreProvider(p));
    }
  }

  Future<void> reload() =>
      Future.wait([for (final p in paths) store(p).resume()]);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      for (final p in paths) {
        store(p).wake();
      }
      reload();
    } else {
      for (final p in paths) {
        store(p).pause();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pages?.unsubscribe(this);
    super.dispose();
  }

  void say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> run(
    ParticipationStore target,
    String method,
    String endpoint, {
    Map<String, dynamic> body = const {},
    String? etag,
    bool keyed = true,
    bool reload = true,
    String? done,
  }) async {
    final ok = await target.command(
      method,
      endpoint,
      body: body,
      etag: etag,
      keyed: keyed,
      reload: reload,
    );
    if (!ok) {
      say(organizerMessage(target.issue));
    } else if (done != null) {
      say(done);
    }
    return ok;
  }
}

/// Page of the organizer: state of the main store, then the content.
class OrganizerScaffold extends StatelessWidget {
  const OrganizerScaffold({
    super.key,
    required this.title,
    required this.main,
    required this.stores,
    required this.onRefresh,
    required this.children,
    this.actions = const [],
    this.fab,
    this.pinned,
    this.loadingMessage = 'Abrindo…',
  });
  final String title, loadingMessage;
  final ParticipationStore main;
  final List<ParticipationStore> stores;
  final Future<void> Function() onRefresh;
  final List<Widget> Function(BuildContext context) children;
  final List<Widget> actions;
  final Widget? Function()? fab;

  /// Stays above the list while it scrolls.
  final Widget Function(BuildContext context)? pinned;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(stores),
    builder: (context, _) {
      final ready = main.document != null;
      final working = stores.any((s) => s.busy || s.loading);
      return Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: ready ? actions : null,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: SizedBox(
              height: 3,
              child: ready && working
                  ? const LinearProgressIndicator(semanticsLabel: 'Atualizando')
                  : null,
            ),
          ),
        ),
        floatingActionButton: ready ? fab?.call() : null,
        body: SafeArea(
          child: !ready
              ? FlowStateView(
                  kind: main.issue == null
                      ? FlowViewState.loading
                      : FlowViewState.error,
                  message: main.issue == null
                      ? loadingMessage
                      : organizerMessage(main.issue),
                  onRetry: main.issue == null ? null : onRefresh,
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      children: [
                        if (pinned != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                            child: pinned!(context),
                          ),
                        Expanded(
                          child: RefreshIndicator(
                            onRefresh: onRefresh,
                            child: ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                12,
                                20,
                                112,
                              ),
                              children: children(context),
                            ),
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

/// Main action of a form: always visible, above the keyboard and never under a
/// message.
class FormFooter extends StatelessWidget {
  const FormFooter({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    ),
  );
}

IconData answerIcon(String? answer) => switch (answer) {
  'GOING' => Icons.check_circle,
  'MAYBE' => Icons.help,
  'DECLINED' => Icons.cancel,
  _ => Icons.radio_button_unchecked,
};
Color answerColor(BuildContext context, String? answer) {
  final colors = Theme.of(context).colorScheme;
  return switch (answer) {
    'GOING' => colors.primary,
    'MAYBE' => colors.tertiary,
    'DECLINED' => colors.error,
    _ => colors.outline,
  };
}

/// One line, one meaning: icon, words and color agree.
class AnswerLine extends StatelessWidget {
  const AnswerLine(this.answer, {super.key, this.text});
  final String? answer, text;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(answerIcon(answer), size: 18, color: answerColor(context, answer)),
      const SizedBox(width: 8),
      Expanded(child: Text(text ?? answerLabel(answer))),
    ],
  );
}

/// Proportions of the answers and their numbers.
class AnswerTotals extends StatelessWidget {
  const AnswerTotals(this.moment, {super.key});
  final MomentTotals moment;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parts = {
      'GOING': moment.going,
      'MAYBE': moment.maybe,
      'DECLINED': moment.declined,
      null: moment.pending,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (moment.invited > 0)
          ExcludeSemantics(
            child: Row(
              children: [
                for (final e in parts.entries)
                  if (e.value > 0)
                    Expanded(
                      flex: e.value,
                      child: Container(
                        height: 10,
                        margin: const EdgeInsets.only(right: 2),
                        decoration: BoxDecoration(
                          color: e.key == null
                              ? theme.colorScheme.outlineVariant
                              : answerColor(context, e.key),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 20,
          runSpacing: 8,
          children: [
            for (final e in parts.entries)
              MergeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      answerIcon(e.key),
                      size: 16,
                      color: answerColor(context, e.key),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${e.value}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Flexible(child: Text(answerCount(e.key, e.value))),
                  ],
                ),
              ),
          ],
        ),
        if (moment.reconfirm > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              moment.reconfirm == 1
                  ? '1 pessoa precisa confirmar de novo'
                  : '${moment.reconfirm} pessoas precisam confirmar de novo',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }
}

/// Which parts of the event an invitation covers. Never leaves it empty.
class MomentPicker extends StatelessWidget {
  const MomentPicker({
    super.key,
    required this.moments,
    required this.selected,
    required this.onChanged,
  });
  final List<MomentTotals> moments;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Convite para', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          for (final m in moments)
            FilterChip(
              label: Text(m.title),
              selected: selected.contains(m.id),
              onSelected: selected.length == 1 && selected.contains(m.id)
                  ? null
                  : (on) => onChanged(
                      on ? {...selected, m.id} : selected.difference({m.id}),
                    ),
            ),
        ],
      ),
      const SizedBox(height: 16),
    ],
  );
}

class Schedule {
  const Schedule(this.start, this.end, this.zone);
  final DateTime? start, end;
  final String zone;
}

/// Start, end and zone together: moving the start keeps the duration.
class ScheduleFields extends StatelessWidget {
  const ScheduleFields({
    super.key,
    required this.value,
    required this.onChanged,
    required this.notice,
    this.enabled = true,
  });
  final Schedule value;
  final ValueChanged<Schedule> onChanged;
  final void Function(String message) notice;
  final bool enabled;

  Future<void> _pick(BuildContext context, bool start) async {
    final now = DateTime.now().toUtc();
    final base = ExperienceTime.local(
      now.add(const Duration(days: 7)),
      value.zone,
    );
    final suggested =
        ExperienceTime.candidates(
          value.zone,
          DateTime.utc(base.year, base.month, base.day, 19),
        ).firstOrNull ??
        now;
    final picked = await pickEventInstant(
      context,
      current: (start ? value.start : value.end ?? value.start) ?? suggested,
      zone: value.zone,
      notice: notice,
    );
    if (picked == null) return;
    if (start) {
      final length = value.start != null && value.end != null
          ? value.end!.difference(value.start!)
          : const Duration(hours: 4);
      onChanged(Schedule(picked, picked.add(length), value.zone));
    } else if (!picked.isAfter(value.start!)) {
      notice('O fim precisa ser depois do início.');
    } else {
      onChanged(Schedule(value.start, picked, value.zone));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _row(
        context,
        'Começa',
        whenLabel(value.start, null, value.zone),
        () => _pick(context, true),
      ),
      if (value.start != null)
        _row(
          context,
          'Termina',
          whenLabel(value.end, null, value.zone),
          () => _pick(context, false),
        ),
      if (value.start != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: enabled
                ? () => onChanged(Schedule(null, null, value.zone))
                : null,
            child: const Text('Deixar a data a definir'),
          ),
        ),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        key: ValueKey(value.zone),
        initialValue: value.zone,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Fuso do evento'),
        items: [
          for (final z in {...brazilZones.keys, value.zone})
            DropdownMenuItem(value: z, child: Text(zoneLabel(z))),
        ],
        onChanged: !enabled
            ? null
            : (z) {
                if (z == null || z == value.zone) return;
                // The clock on the wall stays; only its zone changes.
                DateTime? move(DateTime? v) {
                  if (v == null) return null;
                  final l = ExperienceTime.local(v, value.zone);
                  return ExperienceTime.candidates(
                    z,
                    DateTime.utc(l.year, l.month, l.day, l.hour, l.minute),
                  ).firstOrNull;
                }

                onChanged(Schedule(move(value.start), move(value.end), z));
              },
      ),
      const SizedBox(height: 16),
    ],
  );

  Widget _row(
    BuildContext context,
    String title,
    String text,
    VoidCallback pick,
  ) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.event_outlined),
    title: Text(title),
    subtitle: Text(text),
    trailing: const Icon(Icons.edit_calendar_outlined),
    enabled: enabled,
    onTap: pick,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(FlowRadius.control),
    ),
  );
}
