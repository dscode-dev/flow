import 'package:dio/dio.dart';
import 'package:flow_mobile/features/experiences/data/experiences_repository.dart';
import 'package:flow_mobile/features/experiences/domain/experience.dart';
import 'package:flow_mobile/features/experiences/domain/experience_issue.dart';
import 'package:flow_mobile/features/organizer/door_model.dart';
import 'package:flow_mobile/features/organizer/organizer_model.dart';
import 'package:flow_mobile/features/participation/participation_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

/// Same bodies and models as the organizer screens against the real API.
void main() {
  const origin = String.fromEnvironment('FLOW_GUEST_LIST_CONTRACT_URL');
  test(
    'Flutter/Dio ↔ Go/OpenAPI/PostgreSQL: lista, equipe, programação, nova data e portaria',
    () async {
      final dio = Dio(
        BaseOptions(
          baseUrl: origin,
          followRedirects: false,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      addTearDown(() => dio.close(force: true));
      Future<(ParticipationRepository, DioExperiencesRepository, String)> actor(
        String name,
      ) async {
        final session = (await dio.get<Map<String, dynamic>>(
          '__fixture/session',
          queryParameters: {'actor': name},
        )).data!;
        Future<T> authorize<T>(
          Future<T> Function(String) action, {
          bool replaySafe = false,
        }) => action(session['access'] as String);
        final repository = DioExperiencesRepository(dio, authorize);
        addTearDown(repository.dispose);
        return (
          ParticipationRepository(repository),
          repository,
          session['user_id'] as String,
        );
      }

      final (owner, events, _) = await actor('owner');
      final (helper, helperEvents, helperId) = await actor('participant');
      Future<Map<String, dynamic>> send(
        ParticipationRepository who,
        String method,
        String path, [
        Map<String, dynamic> body = const {},
        String? etag,
      ]) => who.request(
        method,
        path,
        body: body,
        headers: {'Idempotency-Key': const Uuid().v4(), 'If-Match': ?etag},
      );
      Matcher refused(String code) =>
          throwsA(isA<ExperienceIssue>().having((e) => e.code, 'code', code));

      // Announced with the title only; the list starts before publishing.
      var e = await events.create(
        const ExperienceInput(title: 'Casamento da Bia e do Caio'),
        const Uuid().v4(),
      );
      final base = eventApi(e.id), list = '$base/guest-list';
      Future<ListTotals> totals([ParticipationRepository? who]) async =>
          ListTotals.of(await (who ?? owner).request('GET', '$list/summary'))!;
      expect((await totals()).moments, isEmpty);
      var party = Party.fromJson(
        await send(owner, 'POST', '$list/parties', {
          'label': 'Família Souza',
          'group_label': 'Noivo',
          'seats': 3,
          'contact_phone': '81 99999-0000',
          'contact_email': null,
          'respond_by': null,
          'guests': [
            {'name': 'Marcos', 'age_group': 'ADULT'},
            {'name': 'Rita', 'age_group': 'CHILD'},
          ],
        }),
      );
      expect(party.phone, '+5581999990000');
      expect(party.openSeats, 1);
      expect(party.guests.last.child, true);
      expect(party.status(party.momentIds.single), '2 sem resposta');
      await expectLater(
        owner.request('GET', '$list/parties/${party.id}/link'),
        refused('participation_transition'),
      );
      expect((await totals()).canSend, false);

      // Program: the main moment follows the event, others have their own time.
      final start = DateTime.utc(DateTime.now().year + 1, 5, 15, 19);
      final feast = EventMoment.fromJson(
        await send(owner, 'POST', '$base/moments', {
          'title': 'Festa',
          'position': 10,
          'starts_at': start.add(const Duration(hours: 3)).toIso8601String(),
          'ends_at': start.add(const Duration(hours: 9)).toIso8601String(),
          'timezone': 'America/Recife',
          'venue_name': 'Clube Náutico',
          'address': 'Recife',
          'location': null,
        }),
      );
      final program = [
        for (final m
            in (await owner.request('GET', '$base/moments'))['items'] as List)
          EventMoment.fromJson(m as Map<String, dynamic>),
      ];
      expect(program.map((m) => m.title), ['Encontro', 'Festa']);
      await send(owner, 'PUT', '$base/moments/${program.first.id}', {
        'title': 'Cerimônia',
        'position': 0,
      }, '"${program.first.version}"');

      // Team: called by handle or id, sees the list only after accepting.
      await send(owner, 'POST', '$base/team', {
        'user_id': helperId,
        'role': 'MANAGER',
      });
      await expectLater(totals(helper), refused('not_found'));
      final calls =
          (await helper.request('GET', 'v1/me/teams'))['items'] as List;
      expect(calls.single['state'], 'INVITED');
      await send(helper, 'POST', '$base/team/accept');
      final helped = await totals(helper);
      expect(
        (helped.role, helped.canEdit, helped.canPlan),
        ('MANAGER', true, false),
      );
      expect(
        (await helper.request('GET', '$base/team'))['items'],
        hasLength(1),
      );

      // Pasted names and search without accents.
      expect(
        (await send(helper, 'POST', '$list/names', {
          'names': parseNames('1. Tia Lúcia\n- João Pedro\n\n'),
          'group_label': 'Noiva',
          'moment_ids': [feast.id],
        }))['created'],
        2,
      );
      final found =
          (await owner.request(
                'GET',
                list,
                query: {'limit': 50, 'search': 'lucia'},
              ))['items']
              as List;
      expect(
        Party.fromJson(found.single as Map<String, dynamic>).label,
        'Tia Lúcia',
      );

      // Full replacement keeps who stays; an old version is refused.
      final path = '$list/parties/${party.id}';
      Map<String, dynamic> body(List<Guest> guests) => {
        'label': party.label,
        'seats': 3,
        'contact_phone': party.phone,
        'contact_email': null,
        'respond_by': null,
        'moment_ids': [program.first.id, feast.id],
        'guests': [
          for (final g in guests)
            {
              'id': g.id,
              'name': g.name,
              'age_group': g.child ? 'CHILD' : 'ADULT',
            },
        ],
      };
      await send(owner, 'PUT', path, body(party.guests), '"${party.version}"');
      await expectLater(
        send(owner, 'PUT', path, body(party.guests), '"${party.version}"'),
        refused('version_conflict'),
      );
      party = Party.fromJson(
        await send(helper, 'POST', '$path/replies', {
          'guests': [
            {
              'id': party.guests.first.id,
              'answers': [
                {'moment_id': program.first.id, 'answer': 'GOING'},
                {'moment_id': feast.id, 'answer': 'MAYBE'},
              ],
            },
          ],
        }),
      );
      expect(party.status(program.first.id), '1 vai · 1 sem resposta');
      expect(party.guests.first.replies[feast.id]?.byTeam, true);

      e = await events.transition(await events.get(e.id), 'publish');
      final link = await owner.request('GET', '$path/link');
      expect(link['token'], startsWith('fi_'));
      expect(link.containsKey('url'), true);
      await send(owner, 'POST', '$path/link/rotate');
      expect(
        (await owner.request('GET', '$path/link'))['token'],
        isNot(link['token']),
      );

      // The new date asks who had answered to confirm again.
      await owner.request(
        'POST',
        '$base/reschedule',
        body: {
          'starts_at': start.toIso8601String(),
          'ends_at': start.add(const Duration(hours: 1)).toIso8601String(),
          'timezone': 'America/Recife',
          'location': null,
          'venue_name': 'Igreja da Sé',
          'address': 'Olinda',
          'ask_reconfirmation': true,
        },
        headers: {'If-Match': e.etag},
      );
      expect((await helperEvents.get(e.id)).input.venueName, 'Igreja da Sé');
      final after = await totals();
      expect(after.moments.first.reconfirm, 1);
      expect(after.canSend, true);
      expect(Party.fromJson(await owner.request('GET', path)).reconfirm, true);

      // The event is next year: the door shows people and refuses marks.
      final door = '$base/door';
      Future<DoorTotals> atDoor(ParticipationRepository who) async =>
          DoorTotals.of(await who.request('GET', '$door/summary'))!;
      var receiving = await atDoor(helper);
      expect((receiving.canMark, receiving.canEdit), (true, true));
      expect(receiving.moments.map((m) => m.title), ['Cerimônia', 'Festa']);
      expect(receiving.now.open, false);
      expect(
        doorNotice(receiving.now, receiving.asOf),
        contains('3 horas antes'),
      );
      Future<List<DoorEntry>> entries(Map<String, dynamic> query) async => [
        for (final j
            in (await helper.request(
                  'GET',
                  door,
                  query: {'limit': 50, ...query},
                ))['items']
                as List)
          DoorEntry.fromJson(j as Map<String, dynamic>),
      ];
      final arriving = {
        'moment_id': program.first.id,
        'party_id': party.id,
        'guest_ids': [party.guests.first.id],
      };
      await expectLater(
        send(helper, 'POST', '$door/arrivals', arriving),
        refused('checkin_unavailable'),
      );
      // Moved to today by the owner, it opens.
      final soon = DateTime.now().toUtc().add(const Duration(hours: 1));
      e = await events.get(e.id);
      await owner.request(
        'POST',
        '$base/reschedule',
        body: {
          'starts_at': soon.toIso8601String(),
          'ends_at': soon.add(const Duration(hours: 5)).toIso8601String(),
          'timezone': 'America/Recife',
          'location': null,
          'venue_name': 'Igreja da Sé',
          'address': 'Olinda',
          'ask_reconfirmation': false,
        },
        headers: {'If-Match': e.etag},
      );
      receiving = await atDoor(helper);
      expect(receiving.now.id, program.first.id);
      expect(doorNotice(receiving.now, receiving.asOf), isNull);
      final answer = await send(helper, 'POST', '$door/arrivals', {
        ...arriving,
        'companions': [
          {'name': 'Davi', 'age_group': 'CHILD'},
        ],
      });
      expect(answer['already'], isEmpty);
      final family = DoorEntry.fromJson(
        answer['entry'] as Map<String, dynamic>,
      );
      expect(family.openSeats, 0);
      expect(family.people.where((p) => p.arrivedAt != null), hasLength(2));
      expect(family.people.last.child, true);
      expect(
        (await send(helper, 'POST', '$door/arrivals', arriving))['already'],
        [party.guests.first.id],
      );
      final arrived = await entries({'status': 'ARRIVED'});
      expect(arrived.single.label, 'Família Souza');
      expect(await entries({'search': 'lucia'}), isEmpty); // Only at the feast.
      expect(
        (await entries({'search': 'lucia', 'moment_id': feast.id}))
            .single
            .label,
        'Tia Lúcia',
      );
      await send(helper, 'POST', '$door/arrivals/undo', {
        'moment_id': program.first.id,
        'guest_id': party.guests.first.id,
      });
      expect((await atDoor(owner)).moments.first.arrived, 1);

      await expectLater(
        send(owner, 'POST', '$base/moments/${feast.id}/remove'),
        refused('moment_in_use'),
      );
      await send(owner, 'POST', '$path/remove');
      await send(helper, 'POST', '$base/team/$helperId/remove');
      await expectLater(totals(helper), refused('not_found'));
      expect((await totals()).parties, 2);
    },
    skip: origin.isEmpty
        ? 'defina FLOW_GUEST_LIST_CONTRACT_URL pelo teste Go'
        : false,
  );
}
