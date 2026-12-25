import 'package:dio/dio.dart';
import 'package:flow_mobile/app.dart';
import 'package:flow_mobile/core/auth/auth_state.dart';
import 'package:flow_mobile/core/navigation/router.dart';
import 'package:flow_mobile/core/network/http_client.dart';
import 'package:flow_mobile/features/experiences/data/experiences_repository.dart';
import 'package:flow_mobile/features/experiences/domain/experience.dart';
import 'package:flow_mobile/features/experiences/domain/experience_issue.dart';
import 'package:flow_mobile/features/organizer/party_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'auth_fakes.dart';
import 'experience_fakes.dart';

const ceremonyId = '019a1234-0000-7000-8000-00000000000a';
const partyMomentId = '019a1234-0000-7000-8000-00000000000b';
const otherUser = '019a1234-0000-7000-8000-0000000000aa';
String _id(int n) => '019a1234-0000-7000-8000-${n.toString().padLeft(12, '0')}';

typedef Json = Map<String, dynamic>;

/// Small in-memory version of the guest list with the same shapes as the API.
class OrganizerFixture extends FakeExperiencesRepository {
  final calls = <Json>[];
  String role = 'OWNER';
  bool draft = false, network = false;
  AuthIssue? refuse;
  String? inviteUrl = 'https://flow.example/convite#fi_segredo';
  int? capacity;
  int _next = 1;
  final moments = <Json>[];
  final parties = <Json>[];
  final team = <Json>[];
  final teams = <Json>[];

  /// Door: arrivals by "person:moment" and confirmed accounts off the list.
  final arrivals = <String, String>{};
  final accounts = <Json>[];
  bool doorOpen = true;
  String? doorOpens = '2027-05-15T16:00:00Z';
  Duration delay = Duration.zero;

  Json moment(String id, String title, {bool main = false, int position = 0}) =>
      {
        'id': id,
        'title': title,
        'main': main,
        'position': position,
        'version': 1,
        'starts_at': main ? '2027-05-15T19:00:00Z' : '2027-05-15T22:00:00Z',
        'ends_at': main ? '2027-05-15T20:30:00Z' : '2027-05-16T05:00:00Z',
        'timezone': 'America/Recife',
        'venue_name': main ? 'Igreja da Sé' : 'Clube Náutico',
        'address': 'Recife',
        'location': null,
      };

  Json addParty(
    String label,
    List<String> names, {
    int extra = 0,
    String group = '',
    String? phone,
    Map<String, String> answers = const {},
    List<String>? covers,
  }) {
    if (moments.isEmpty) {
      moments.add(moment(ceremonyId, 'Encontro', main: true));
    }
    final on = covers ?? [for (final m in moments) m['id'] as String];
    final p = {
      'id': _id(_next++),
      'label': label,
      'group_label': group,
      'seats': names.length + extra,
      'contact_phone': phone,
      'contact_email': null,
      'respond_by': null,
      'last_reply_at': null,
      'version': 1,
      'moment_ids': on,
      'guests': [
        for (final n in names)
          {
            'id': _id(1000 + _next++),
            'name': n,
            'age_group': 'ADULT',
            'added_by': 'TEAM',
            'linked': false,
            'replies': [
              if (answers[n] case final a?)
                for (final m in on) reply(m, a),
            ],
          },
      ],
    };
    parties.add(p);
    return p;
  }

  Json reply(String moment, String answer) => {
    'moment_id': moment,
    'answer': answer,
    'reconfirm': false,
    'answered_by': 'TEAM',
    'answered_at': '2026-12-25T12:00:00Z',
  };

  Json summary() {
    final guests = [
      for (final p in parties) ...(p['guests'] as List).cast<Json>(),
    ];
    final manage = {'OWNER', 'HOST', 'MANAGER'}.contains(role);
    return {
      'role': role,
      'can_edit': manage,
      'can_send': manage && !draft,
      'parties': parties.length,
      'seats': parties.fold<int>(0, (n, p) => n + (p['seats'] as int)),
      'guests': guests.length,
      'children': 0,
      'groups': {
        for (final p in parties)
          if (p['group_label'] != '') p['group_label'],
      }.toList(),
      'capacity': capacity,
      'occupied': 0,
      'moments': [
        for (final m in moments)
          () {
            final covered = [
              for (final p in parties)
                if ((p['moment_ids'] as List).contains(m['id']))
                  ...(p['guests'] as List).cast<Json>(),
            ];
            int count(String a) => covered
                .where(
                  (g) => (g['replies'] as List).any(
                    (r) => r['moment_id'] == m['id'] && r['answer'] == a,
                  ),
                )
                .length;
            final going = count('GOING'),
                maybe = count('MAYBE'),
                declined = count('DECLINED');
            return {
              'moment_id': m['id'],
              'title': m['title'],
              'main': m['main'],
              'invited': covered.length,
              'going': going,
              'maybe': maybe,
              'declined': declined,
              'pending': covered.length - going - maybe - declined,
              'reconfirm': 0,
            };
          }(),
      ],
    };
  }

  @override
  Future<Json> discoveryRequest(
    String method,
    String path, {
    Object? body,
    Json? query,
    Json? headers,
    CancelToken? cancel,
  }) async {
    calls.add({
      'method': method,
      'path': path,
      'body': body,
      'query': query,
      'headers': headers,
    });
    if (network) throw const ExperienceIssue('network');
    if (method != 'GET' && refuse != null) throw refuse!;
    if (method != 'GET' && delay > Duration.zero) await Future.delayed(delay);
    if (path == 'v1/me/teams') return {'items': teams};
    if (path == 'v1/me/agenda') return {'items': <Json>[], 'next_cursor': null};
    const base = 'v1/experiences/$experienceId';
    if (!path.startsWith(base)) return {'items': <Json>[]};
    final rest = path.substring(base.length);
    final input = body is Json ? body : <String, dynamic>{};
    if (rest.startsWith('/team')) return _team(method, rest, input);
    if (rest == '/participation') {
      return {
        'state': 'NONE',
        'mode': 'INVITE',
        'is_owner': role == 'OWNER',
        'actions': <String>[],
      };
    }
    if (role.isEmpty) throw const ExperienceIssue('not_found', status: 404);
    if (rest.startsWith('/moments')) return _moments(method, rest, input);
    if (rest == '/reschedule') return {};
    if (rest.startsWith('/door')) return _door(method, rest, query, input);
    if (rest == '/check-ins/validate') {
      arrivals['${accounts.first['id']}:'] = '2027-05-15T19:20:00Z';
      return {
        'user_id': accounts.first['id'],
        'display_name': accounts.first['name'],
      };
    }
    if (rest == '/guest-list/summary') return summary();
    if (rest == '/guest-list') {
      final search = (query?['search'] as String? ?? '').toLowerCase();
      final answer = query?['answer'];
      return {
        'items': [
          for (final p in parties)
            if ((p['label'] as String).toLowerCase().contains(search) &&
                (answer == null ||
                    (p['guests'] as List).any(
                      (g) =>
                          (g['replies'] as List).any(
                            (r) => r['answer'] == answer,
                          ) ||
                          answer == 'PENDING' && (g['replies'] as List).isEmpty,
                    )))
              p,
        ],
        'next_cursor': null,
      };
    }
    if (rest == '/guest-list/names') {
      final names = (input['names'] as List).cast<String>();
      for (final n in names) {
        addParty(n, [n], group: input['group_label'] as String? ?? '');
      }
      return {'created': names.length};
    }
    if (rest == '/guest-list/parties') return _save(null, input);
    final parts = rest.split('/');
    final party = parties.where((p) => p['id'] == parts[3]).firstOrNull;
    if (party == null) throw const ExperienceIssue('not_found', status: 404);
    switch (parts.skip(4).join('/')) {
      case '':
        return method == 'PUT' ? _save(party, input) : party;
      case 'link':
        return {
          'party_id': party['id'],
          'token': 'fi_segredo',
          'url': inviteUrl,
        };
      case 'link/rotate':
        return party;
      case 'remove':
        parties.remove(party);
        return {'id': party['id'], 'removed': true};
      default:
        for (final g in input['guests'] as List) {
          final guest = (party['guests'] as List).firstWhere(
            (x) => x['id'] == g['id'],
          );
          guest['replies'] = [
            for (final a in g['answers'] as List)
              reply(a['moment_id'] as String, a['answer'] as String),
          ];
        }
        return party;
    }
  }

  Json entry(Json party, String? moment) => {
    'id': party['id'],
    'kind': 'PARTY',
    'label': party['label'],
    'group_label': party['group_label'],
    'handle': null,
    'open_seats': (party['seats'] as int) - (party['guests'] as List).length,
    'people': [
      for (final g in (party['guests'] as List).cast<Json>())
        {
          'id': g['id'],
          'name': g['name'],
          'age_group': g['age_group'],
          'linked': g['linked'],
          'blocked': g['blocked'] == true,
          'answer': (g['replies'] as List)
              .where((r) => r['moment_id'] == moment)
              .firstOrNull?['answer'],
          'arrived_at': arrivals['${g['id']}:${moment ?? ''}'],
        },
    ],
  };
  Json accountEntry(Json a) => {
    'id': a['id'],
    'kind': 'ACCOUNT',
    'label': a['name'],
    'group_label': '',
    'handle': a['handle'],
    'open_seats': 0,
    'people': [
      {
        'id': a['id'],
        'name': a['name'],
        'age_group': 'ADULT',
        'linked': true,
        'blocked': false,
        'answer': 'GOING',
        'arrived_at': arrivals['${a['id']}:'],
      },
    ],
  };
  List<Json> doorEntries(String? moment) => [
    for (final p in parties)
      if (moment != null && (p['moment_ids'] as List).contains(moment))
        entry(p, moment),
    if (moment == null || moment == ceremonyId)
      for (final a in accounts) accountEntry(a),
  ];

  Json _door(String method, String rest, Json? query, Json input) {
    final first = moments.isEmpty ? null : ceremonyId;
    if (rest == '/door/summary') {
      return {
        'role': role,
        'can_mark': role != 'VIEWER',
        'can_edit': {'OWNER', 'HOST', 'MANAGER'}.contains(role),
        'as_of': '2027-05-15T19:10:00Z',
        'moments': [
          for (final m
              in moments.isEmpty
                  ? [moment('', 'Encontro', main: true)]
                  : moments)
            () {
              final id = m['id'] == '' ? null : m['id'] as String;
              final all = [
                for (final e in doorEntries(id))
                  ...(e['people'] as List).cast<Json>(),
              ];
              final going = all.where((p) => p['answer'] == 'GOING');
              return {
                'moment_id': id,
                'title': m['title'],
                'main': m['main'],
                'starts_at': m['starts_at'],
                'timezone': m['timezone'],
                'open': doorOpen && m['main'] == true,
                'opens_at': doorOpens,
                'closes_at': '2027-05-16T11:00:00Z',
                'invited': all.length,
                'expected': going.length,
                'arrived': all.where((p) => p['arrived_at'] != null).length,
                'waiting': going.where((p) => p['arrived_at'] == null).length,
              };
            }(),
        ],
      };
    }
    if (method == 'GET') {
      final moment = query?['moment_id'] as String? ?? first;
      final search = (query?['search'] as String? ?? '').toLowerCase();
      final status = query?['status'];
      return {
        'items': [
          for (final e in doorEntries(moment))
            if ('${e['label']} ${(e['people'] as List).map((p) => p['name']).join(' ')}'
                    .toLowerCase()
                    .contains(search) &&
                (status == null ||
                    (e['people'] as List).any(
                      (p) => status == 'ARRIVED'
                          ? p['arrived_at'] != null
                          : p['arrived_at'] == null && p['answer'] == 'GOING',
                    )))
              e,
        ],
        'next_cursor': null,
      };
    }
    final part = input['moment_id'] as String? ?? first;
    final already = <String>[];
    void mark(String id, String key) {
      if (arrivals.containsKey(key)) {
        already.add(id);
      } else {
        arrivals[key] = '2027-05-15T19:12:00Z';
      }
    }

    if (rest.endsWith('/undo')) {
      final id = input['guest_id'] ?? input['user_id'];
      arrivals.remove('$id:${input['user_id'] == null ? part : ''}');
      return {
        'already': already,
        'entry': doorEntries(part)
            .firstWhere((e) => (e['people'] as List).any((p) => p['id'] == id)),
      };
    }
    if (input['user_id'] case final String id) {
      mark(id, '$id:');
      return {
        'already': already,
        'entry': accountEntry(accounts.firstWhere((a) => a['id'] == id)),
      };
    }
    final party = parties.firstWhere((p) => p['id'] == input['party_id']);
    for (final c in input['companions'] as List? ?? const []) {
      final id = _id(7000 + _next++);
      party['guests'] = [
        ...party['guests'] as List,
        {
          'id': id,
          'name': c['name'],
          'age_group': c['age_group'],
          'added_by': 'TEAM',
          'linked': false,
          'replies': <Json>[],
        },
      ];
      mark(id, '$id:$part');
    }
    for (final id in (input['guest_ids'] as List? ?? const []).cast<String>()) {
      mark(id, '$id:$part');
    }
    return {'entry': entry(party, part), 'already': already};
  }

  Json _save(Json? current, Json input) {
    final guests = (input['guests'] as List).cast<Json>();
    final p =
        current ?? addParty('', [for (final g in guests) g['name'] as String]);
    final old = {
      for (final g in p['guests'] as List) g['id'] as String: g as Json,
    };
    p
      ..['label'] = input['label'] ?? guests.first['name']
      ..['group_label'] = input['group_label'] ?? ''
      ..['seats'] = input['seats']
      ..['contact_phone'] = input['contact_phone']
      ..['contact_email'] = input['contact_email']
      ..['respond_by'] = input['respond_by']
      ..['version'] = (p['version'] as int) + (current == null ? 0 : 1);
    if (current != null) {
      p['guests'] = [
        for (final g in guests)
          {
            ...?old[g['id']],
            'id': g['id'] ?? _id(5000 + _next++),
            'name': g['name'],
            'age_group': g['age_group'],
            'added_by': 'TEAM',
            'linked': false,
            'replies': old[g['id']]?['replies'] ?? <Json>[],
          },
      ];
    }
    return p;
  }

  Json _moments(String method, String rest, Json input) {
    if (method == 'GET') return {'items': moments};
    final parts = rest.split('/');
    if (method == 'POST' && parts.length == 2) {
      if (moments.isEmpty) {
        moments.add(moment(ceremonyId, 'Encontro', main: true));
      }
      final m = {...moment(_id(9000 + _next++), 'x'), ...input};
      moments.add(m);
      return m;
    }
    final m = moments.firstWhere((m) => m['id'] == parts[2]);
    if (parts.length == 4) {
      moments.remove(m);
      return {'id': m['id'], 'removed': true};
    }
    return m..addAll({...input, 'version': (m['version'] as int) + 1});
  }

  Json _team(String method, String rest, Json input) {
    if (method == 'GET') return {'items': team, 'role': role};
    if (rest == '/team/accept') {
      teams.first['state'] = 'ACTIVE';
      return {};
    }
    if (rest == '/team/decline') {
      teams.clear();
      return {};
    }
    if (rest == '/team') {
      team.add({
        'user_id': otherUser,
        'display_name': 'Lia Prado',
        'handle': input['handle'],
        'role': input['role'],
        'state': 'INVITED',
        'version': 1,
      });
      return team.last;
    }
    if (rest.endsWith('/role')) return team.last..['role'] = input['role'];
    return team.removeLast();
  }
}

Future<ProviderContainer> mountOrganizer(
  WidgetTester tester,
  OrganizerFixture repo,
  String path, {
  List<Uri>? launched,
  bool launches = true,
}) async {
  final rig = Rig();
  await rig.login(completed: true);
  rig.api.serverUser = completeUser;
  rig.auth.lifecycle(false);
  repo.current = sampleExperience(
    creator: repo.role == 'OWNER' ? 'user' : 'creator',
    version: 7,
    status: repo.draft ? ExperienceStatus.draft : ExperienceStatus.published,
    input: ExperienceInput(
      title: 'Casamento da Bia e do Caio',
      startsAt: DateTime.utc(2027, 5, 15, 19),
      endsAt: DateTime.utc(2027, 5, 16, 5),
      timezone: 'America/Recife',
      venueName: 'Igreja da Sé',
      address: 'Alto da Sé, Olinda',
      location: const GeoPoint(-8.01, -34.85),
    ),
    phase: repo.draft ? null : 'UPCOMING',
  );
  final container = ProviderContainer(
    overrides: [
      authControllerProvider.overrideWithValue(rig.auth),
      httpClientProvider.overrideWithValue(
        Dio(BaseOptions(baseUrl: 'https://test.invalid/')),
      ),
      experiencesRepositoryProvider.overrideWithValue(repo),
      inviteLauncherProvider.overrideWithValue((uri) async {
        launched?.add(uri);
        return launches;
      }),
    ],
  );
  addTearDown(() {
    container.dispose();
    rig.auth.dispose();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const FlowApp()),
  );
  await tester.pumpAndSettle();
  container.read(routerProvider).go(path);
  await tester.pumpAndSettle();
  return container;
}
