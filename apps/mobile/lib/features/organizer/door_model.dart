import '../experiences/domain/experience.dart';
import '../experiences/domain/experience_time.dart';
import 'organizer_model.dart';

/// One part of the event as the door sees it. Without a guest list there is a
/// single one, without ID.
class DoorMoment {
  DoorMoment.fromJson(Map<String, dynamic> j)
    : id = j['moment_id'] as String?,
      title = j['title'] as String,
      startsAt = instant(j['starts_at']),
      timezone = j['timezone'] as String?,
      open = j['open'] == true,
      opensAt = instant(j['opens_at']),
      closesAt = instant(j['closes_at']),
      invited = j['invited'] as int,
      expected = j['expected'] as int,
      arrived = j['arrived'] as int,
      waiting = j['waiting'] as int;
  final String? id, timezone;
  final String title;
  final bool open;
  final DateTime? startsAt, opensAt, closesAt;
  final int invited, expected, arrived, waiting;
}

class DoorTotals {
  DoorTotals.fromJson(Map<String, dynamic> j)
    : canMark = j['can_mark'] == true,
      canEdit = j['can_edit'] == true,
      asOf = instant(j['as_of']) ?? DateTime.now().toUtc(),
      moments = [
        for (final m in j['moments'] as List)
          DoorMoment.fromJson(m as Map<String, dynamic>),
      ];
  static DoorTotals? of(Map<String, dynamic>? j) =>
      j?['can_mark'] is bool && j?['moments'] is List
      ? DoorTotals.fromJson(j!)
      : null;
  final bool canMark, canEdit;
  final DateTime asOf;
  final List<DoorMoment> moments;

  /// The part being received now: the open one that started last or is about to.
  DoorMoment get now {
    final soon = asOf.add(const Duration(hours: 1));
    DoorMoment? best;
    for (final m in moments.where((m) => m.open)) {
      final started = m.startsAt == null || !m.startsAt!.isAfter(soon);
      if (best == null ||
          started &&
              m.startsAt != null &&
              (best.startsAt == null || m.startsAt!.isAfter(best.startsAt!))) {
        best = m;
      }
    }
    return best ?? moments.first;
  }
}

class DoorPerson {
  DoorPerson.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['name'] as String,
      child = j['age_group'] == 'CHILD',
      answer = j['answer'] as String?,
      blocked = j['blocked'] == true,
      arrivedAt = instant(j['arrived_at']);
  final String id, name;
  final String? answer;
  final bool child, blocked;
  final DateTime? arrivedAt;
  bool get waiting => arrivedAt == null && answer == 'GOING';
}

class DoorEntry {
  DoorEntry.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      account = j['kind'] == 'ACCOUNT',
      label = j['label'] as String,
      group = j['group_label'] as String? ?? '',
      handle = j['handle'] as String?,
      openSeats = j['open_seats'] as int? ?? 0,
      people = [
        for (final p in j['people'] as List)
          DoorPerson.fromJson(p as Map<String, dynamic>),
      ];
  final String id, label, group;
  final String? handle;
  final bool account;
  final int openSeats;
  final List<DoorPerson> people;

  /// Who can be received together. Whoever said no is marked one by one.
  List<DoorPerson> get together => [
    for (final p in people)
      if (p.arrivedAt == null && !p.blocked && p.answer != 'DECLINED') p,
  ];
}

/// "20:14" in the time of the event.
String hourLabel(DateTime at, String? zone) {
  DateTime local;
  try {
    local = zone == null ? at.toLocal() : ExperienceTime.local(at, zone);
  } catch (_) {
    local = at.toLocal();
  }
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

String personStatus(DoorPerson p, String? zone) => p.arrivedAt != null
    ? 'Entrou às ${hourLabel(p.arrivedAt!, zone)}'
    : p.blocked
    ? 'Entrada bloqueada por quem organiza'
    : switch (p.answer) {
        'GOING' => 'Confirmou presença',
        'MAYBE' => 'Tinha respondido talvez',
        'DECLINED' => 'Tinha dito que não vem',
        _ => 'Não tinha respondido',
      };

/// Why nobody can be marked now; null while the door is open.
String? doorNotice(DoorMoment m, DateTime now) => m.open
    ? null
    : m.opensAt == null
    ? 'A portaria abre quando o evento tiver data.'
    : now.isBefore(m.opensAt!)
    ? 'A portaria abre ${whenLabel(m.opensAt, null, m.timezone)}, 3 horas antes do início.'
    : 'A portaria está fechada. Abaixo está o registro de quem entrou.';
