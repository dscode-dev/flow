import '../experiences/domain/experience.dart';
import '../experiences/domain/experience_issue.dart';
import '../experiences/domain/experience_time.dart';
import '../participation/participation_repository.dart';

String eventApi(String id) => 'v1/experiences/$id';

class EventMoment {
  EventMoment.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      title = j['title'] as String,
      main = j['main'] == true,
      position = j['position'] as int? ?? 0,
      version = j['version'] as int? ?? 1,
      startsAt = instant(j['starts_at']),
      endsAt = instant(j['ends_at']),
      timezone = j['timezone'] as String?,
      venue = j['venue_name'] as String? ?? '',
      address = j['address'] as String? ?? '',
      location = j['location'] as Map<String, dynamic>?;
  final String id, title, venue, address;
  final bool main;
  final int position, version;
  final DateTime? startsAt, endsAt;
  final String? timezone;
  final Map<String, dynamic>? location;
}

/// Totals of one moment, as the server counted them.
class MomentTotals {
  MomentTotals.fromJson(Map<String, dynamic> j)
    : id = j['moment_id'] as String,
      title = j['title'] as String,
      main = j['main'] == true,
      invited = j['invited'] as int,
      going = j['going'] as int,
      maybe = j['maybe'] as int,
      declined = j['declined'] as int,
      pending = j['pending'] as int,
      reconfirm = j['reconfirm'] as int;
  final String id, title;
  final bool main;
  final int invited, going, maybe, declined, pending, reconfirm;
}

class ListTotals {
  ListTotals.fromJson(Map<String, dynamic> j)
    : role = j['role'] as String,
      canEdit = j['can_edit'] == true,
      canSend = j['can_send'] == true,
      parties = j['parties'] as int,
      guests = j['guests'] as int,
      children = j['children'] as int,
      occupied = j['occupied'] as int,
      capacity = j['capacity'] as int?,
      groups = (j['groups'] as List).cast<String>(),
      moments = [
        for (final m in j['moments'] as List)
          MomentTotals.fromJson(m as Map<String, dynamic>),
      ];

  /// Null while there is no document or when it is not a summary.
  static ListTotals? of(Map<String, dynamic>? j) =>
      j?['role'] is String && j?['moments'] is List
      ? ListTotals.fromJson(j!)
      : null;
  final String role;
  final bool canEdit, canSend;
  final int parties, guests, children, occupied;
  final int? capacity;
  final List<String> groups;
  final List<MomentTotals> moments;
  bool get canPlan => role == 'OWNER' || role == 'HOST';
}

class GuestReply {
  const GuestReply(this.answer, this.reconfirm, this.byTeam);
  final String answer;
  final bool reconfirm, byTeam;
}

class Guest {
  Guest.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['name'] as String,
      child = j['age_group'] == 'CHILD',
      companion = j['added_by'] == 'GUEST',
      linked = j['linked'] == true,
      replies = {
        for (final r in j['replies'] as List)
          r['moment_id'] as String: GuestReply(
            r['answer'] as String,
            r['reconfirm'] == true,
            r['answered_by'] == 'TEAM',
          ),
      };
  final String id, name;
  final bool child, companion, linked;
  final Map<String, GuestReply> replies;
}

class Party {
  Party.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      label = j['label'] as String,
      group = j['group_label'] as String? ?? '',
      seats = j['seats'] as int,
      phone = j['contact_phone'] as String?,
      email = j['contact_email'] as String?,
      respondBy = instant(j['respond_by']),
      version = j['version'] as int,
      momentIds = (j['moment_ids'] as List).cast<String>(),
      guests = [
        for (final g in j['guests'] as List)
          Guest.fromJson(g as Map<String, dynamic>),
      ];
  final String id, label, group;
  final String? phone, email;
  final int seats, version;
  final DateTime? respondBy;
  final List<String> momentIds;
  final List<Guest> guests;
  int get openSeats => seats - guests.length;

  /// "2 vão · 1 sem resposta" for one moment; a single name reads "Vai".
  String status(String moment) {
    if (guests.length == 1) {
      return answerLabel(guests.single.replies[moment]?.answer);
    }
    final count = <String?, int>{};
    for (final g in guests) {
      final a = g.replies[moment]?.answer;
      count[a] = (count[a] ?? 0) + 1;
    }
    return [
      for (final a in answers)
        if (count[a] case final n?) '$n ${answerCount(a, n)}',
    ].join(' · ');
  }

  bool get reconfirm =>
      guests.any((g) => g.replies.values.any((r) => r.reconfirm));
}

/// Null is "no answer yet"; the order is the one shown everywhere.
const answers = <String?>['GOING', 'MAYBE', 'DECLINED', null];
String answerLabel(String? answer) => switch (answer) {
  'GOING' => 'Vai',
  'MAYBE' => 'Talvez',
  'DECLINED' => 'Não vai',
  _ => 'Sem resposta',
};
String answerCount(String? answer, int n) => switch (answer) {
  'GOING' => n == 1 ? 'vai' : 'vão',
  'MAYBE' => 'talvez',
  'DECLINED' => n == 1 ? 'não vai' : 'não vão',
  _ => 'sem resposta',
};
String people(int n) => n == 1 ? '1 pessoa' : '$n pessoas';
String seatsLabel(int n) => n == 1 ? '1 lugar livre' : '$n lugares livres';
String joinNames(Iterable<String> all) {
  final names = all.toList();
  return names.length < 2
      ? names.join()
      : '${names.sublist(0, names.length - 1).join(', ')} e ${names.last}';
}

const teamRoles = {
  'HOST': (
    'Organiza junto',
    'Cuida da lista, da programação, da data e da equipe.',
  ),
  'MANAGER': (
    'Cuida da lista',
    'Adiciona convidados, envia convites e registra respostas.',
  ),
  'DOOR': (
    'Recebe na entrada',
    'Marca quem chegou. Vê nomes e respostas, sem contatos.',
  ),
  'VIEWER': ('Só acompanha', 'Vê nomes e respostas, sem mudar nada.'),
};
String roleLabel(String? role) => role == 'OWNER'
    ? 'Criou o evento'
    : teamRoles[role]?.$1 ?? 'Papel indisponível';

/// Commands interrupted by leaving the app end without an issue.
String organizerMessage(Object? issue) {
  if (issue == null) {
    return 'O envio foi interrompido. Toque de novo para confirmar.';
  }
  return switch (issue is AuthIssue ? issue.code : '') {
    'party_seats_exceeded' => 'Há mais pessoas do que lugares neste convite.',
    'guest_list_limit' => 'O limite deste evento foi atingido.',
    'moment_in_use' =>
      'Há convites que valem só para este momento. Mude esses convites antes.',
    'checkin_unavailable' => 'A portaria não está aberta agora.',
    'capacity_full' =>
      'O evento está lotado. Aumente a capacidade ou libere um lugar.',
    'version_conflict' => 'Alguém mudou isto enquanto você editava. Volte, confira e tente de novo.',
    'participation_transition' ||
    'invalid_transition' => 'O evento não permite mais esta mudança.',
    'invitation_unavailable' =>
      'Não encontrei essa pessoa no Flow. Confira o @ dela.',
    'invalid_request' => 'Confira os dados preenchidos e tente de novo.',
    'rate_limited' => 'Muitas mudanças em um minuto. Aguarde um pouco.',
    'not_found' => 'Isto não existe mais ou você perdeu o acesso.',
    'network' => 'Sem conexão. Nada se perdeu: tente de novo.',
    _ => participationMessage(issue),
  };
}

const brazilZones = {
  'America/Sao_Paulo': 'Horário de Brasília',
  'America/Manaus': 'Horário do Amazonas',
  'America/Rio_Branco': 'Horário do Acre',
  'America/Noronha': 'Horário de Fernando de Noronha',
};
String zoneLabel(String zone) =>
    brazilZones[zone] ??
    'Horário de ${zone.split('/').last.replaceAll('_', ' ')}';

/// Only a starting point, always visible and editable.
String guessZone([Duration? offset]) =>
    switch ((offset ?? DateTime.now().timeZoneOffset).inHours) {
      -2 => 'America/Noronha',
      -4 => 'America/Manaus',
      -5 => 'America/Rio_Branco',
      _ => 'America/Sao_Paulo',
    };

String _two(int n) => n.toString().padLeft(2, '0');
String dayLabel(DateTime local) =>
    '${const ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'][local.weekday - 1]}, ${_two(local.day)}/${_two(local.month)}/${local.year}';

/// "sáb, 15/05/2027, 19:00 às 02:00" in the time of the event.
String whenLabel(DateTime? start, DateTime? end, String? zone) {
  if (start == null || zone == null) return 'Data a definir';
  try {
    final a = ExperienceTime.local(start, zone);
    final text = '${dayLabel(a)}, ${_two(a.hour)}:${_two(a.minute)}';
    if (end == null) return text;
    final b = ExperienceTime.local(end, zone);
    final hour = '${_two(b.hour)}:${_two(b.minute)}';
    return end.difference(start) < const Duration(hours: 24)
        ? '$text às $hour'
        : '$text até ${dayLabel(b)}, $hour';
  } catch (_) {
    return 'Data indisponível neste aparelho';
  }
}

/// Names pasted from a chat or notes: one per line, without list markers.
List<String> parseNames(String raw) => [
  for (final line in raw.split(RegExp(r'[\r\n]+')))
    if (line
            .replaceFirst(RegExp(r'^\s*(?:[-*•–✓]+|\d{1,4}\s*[.)\-–])\s*'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim()
        case final name when name.isNotEmpty)
      name,
];

/// Prepared for the organizer to review and send; the Flow sends nothing.
String inviteText({
  required String title,
  required Party party,
  required String url,
}) {
  final many = party.seats > 1;
  final deadline = party.respondBy == null
      ? ''
      : ' até ${_two(party.respondBy!.toLocal().day)}/${_two(party.respondBy!.toLocal().month)}';
  return 'Oi, ${party.label}! ${many ? 'Vocês estão convidados' : 'Tem um convite pra você'}: $title.\n'
      '${many ? 'Vejam os detalhes e respondam' : 'Veja os detalhes e responda'}$deadline por aqui, sem precisar de cadastro:\n$url';
}

/// A new part of the program enters by its start time, between its neighbours.
int positionFor(DateTime? start, List<EventMoment> all) {
  final others = all.where((m) => !m.main).toList();
  if (others.isEmpty) return 10;
  final last = others.map((m) => m.position).reduce((a, b) => a > b ? a : b);
  if (start == null) return (last + 10).clamp(0, 1000);
  EventMoment? before, after;
  for (final m in others) {
    if (m.startsAt == null) continue;
    if (m.startsAt!.isAfter(start)) {
      after ??= m;
    } else {
      before = m;
    }
  }
  if (after == null) return (last + 10).clamp(0, 1000);
  final low = before?.position ?? 0;
  return low + (after.position - low) ~/ 2;
}
