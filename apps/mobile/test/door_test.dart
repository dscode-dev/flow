import 'package:flow_mobile/core/auth/auth_state.dart';
import 'package:flow_mobile/features/experiences/domain/experience_issue.dart';
import 'package:flow_mobile/features/organizer/door_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/experience_fakes.dart';
import 'support/organizer_fakes.dart';

const page = '/experiences/$experienceId/door';
const ana = '019a1234-0000-7000-8000-0000000000c1';

Future<void> tapOn(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      180,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Finder enter(String name) => find.bySemanticsLabel('Marcar entrada de $name');
Iterable<Map<String, dynamic>> writes(OrganizerFixture r) =>
    r.calls.where((c) => c['method'] != 'GET');

OrganizerFixture wedding() {
  final r = OrganizerFixture();
  r.moments.addAll([
    r.moment(ceremonyId, 'Cerimônia', main: true),
    r.moment(partyMomentId, 'Festa', position: 10),
  ]);
  r.addParty(
    'Família Souza',
    ['Marcos', 'Rita', 'Bia'],
    extra: 1,
    group: 'Noivo',
    answers: {'Marcos': 'GOING', 'Rita': 'GOING', 'Bia': 'DECLINED'},
  );
  r.addParty('Tia Lúcia', ['Tia Lúcia']);
  return r;
}

Future<ProviderContainer> open(
  WidgetTester tester,
  OrganizerFixture repo, [
  String path = page,
]) {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  return mountOrganizer(tester, repo, path);
}

void main() {
  group('modelo da portaria', () {
    Map<String, dynamic> moment(String id, String start, bool open) => {
      'moment_id': id,
      'title': id,
      'starts_at': start,
      'timezone': 'America/Recife',
      'open': open,
      'opens_at': start,
      'closes_at': null,
      'invited': 0,
      'expected': 0,
      'arrived': 0,
      'waiting': 0,
    };
    DoorTotals at(String now, List<Map<String, dynamic>> all) =>
        DoorTotals.fromJson({
          'can_mark': true,
          'can_edit': true,
          'as_of': now,
          'moments': all,
        });
    test('abre no momento que está recebendo gente agora', () {
      final all = [
        moment('cerimônia', '2027-05-15T19:00:00Z', true),
        moment('festa', '2027-05-15T22:00:00Z', true),
      ];
      expect(at('2027-05-15T18:30:00Z', all).now.id, 'cerimônia');
      expect(at('2027-05-15T20:00:00Z', all).now.id, 'cerimônia');
      expect(at('2027-05-15T21:15:00Z', all).now.id, 'festa');
      expect(at('2027-05-15T23:15:00Z', all).now.id, 'festa');
      all.first['open'] = false;
      expect(at('2027-05-15T18:30:00Z', all).now.id, 'festa');
      all.last['open'] = false;
      expect(at('2027-05-15T18:30:00Z', all).now.id, 'cerimônia');
    });
    test('horário da entrada no fuso do evento', () {
      final instant = DateTime.utc(2027, 5, 16, 1, 5);
      expect(hourLabel(instant, 'America/Recife'), '22:05');
      expect(hourLabel(instant, 'America/Manaus'), '21:05');
      expect(hourLabel(instant, 'Fuso/Inexistente'), isNotEmpty);
    });
    test('avisos de portaria fechada explicam o motivo', () {
      final m = moment('x', '2027-05-15T16:00:00Z', false);
      final before = DateTime.utc(2027, 5, 10), after = DateTime.utc(2027, 6);
      expect(
        doorNotice(DoorMoment.fromJson(m), before),
        contains('15/05/2027, 13:00'),
      );
      expect(doorNotice(DoorMoment.fromJson(m), after), contains('fechada'));
      m['opens_at'] = null;
      expect(
        doorNotice(DoorMoment.fromJson(m), before),
        contains('tiver data'),
      );
      m['open'] = true;
      expect(doorNotice(DoorMoment.fromJson(m), before), isNull);
    });
  });

  testWidgets('do painel à entrada: um, a família junta e quem veio a mais', (
    tester,
  ) async {
    final repo = wedding()..role = 'DOOR';
    await open(tester, repo, '/experiences/$experienceId');
    await tapOn(tester, find.text('Portaria'));
    expect(
      find.text('Faltam chegar 2 pessoas que confirmaram'),
      findsOneWidget,
    );
    expect(find.text('Tinha dito que não vem'), findsOneWidget);
    await tapOn(tester, enter('Rita'));
    expect(writes(repo).single['path'], endsWith('/door/arrivals'));
    expect(writes(repo).single['headers']['Idempotency-Key'], isNotNull);
    expect(find.text('Entrou às 16:12'), findsOneWidget);
    expect(find.text('Falta chegar 1 pessoa que confirmou'), findsOneWidget);
    expect(find.text('pessoa entrou'), findsOneWidget);
    // Only Marcos is left to be received without a special look.
    expect(find.textContaining('Entraram os'), findsNothing);
    await tapOn(tester, find.text('Veio mais alguém'));
    expect(find.textContaining('ainda tem 1 lugar livre'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Nome'), 'Davi');
    await tester.pump();
    await tapOn(tester, find.text('É criança'));
    await tapOn(tester, find.text('Marcar entrada'));
    expect(writes(repo).last['body']['companions'], [
      {'name': 'Davi', 'age_group': 'CHILD'},
    ]);
    expect(find.text('Davi (criança)'), findsOneWidget);
    expect(find.text('Veio mais alguém'), findsNothing);
    expect(find.text('pessoas entraram'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('família inteira de uma vez, sem quem disse que não vem', (
    tester,
  ) async {
    final repo = wedding();
    await open(tester, repo);
    await tapOn(tester, find.text('Entraram os 2'));
    expect(writes(repo).single['body']['guest_ids'], hasLength(2));
    expect(find.text('Todos que confirmaram já entraram'), findsOneWidget);
    expect(find.text('Entrou às 16:12'), findsNWidgets(2));
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Faltam chegar'));
    expect(find.text('Todos que confirmaram já entraram.'), findsOneWidget);
    expect(find.text('Colocar na lista'), findsNothing);
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Já entraram'));
    expect(find.text('Família Souza'), findsOneWidget);
    expect(find.text('Tia Lúcia'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dois toques seguidos entram na fila e nenhum se perde', (
    tester,
  ) async {
    final repo = wedding()..delay = const Duration(milliseconds: 300);
    await open(tester, repo);
    await tester.tap(enter('Marcos'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(enter('Marcos'), findsNothing); // Cannot be sent twice.
    await tester.tap(enter('Rita'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(writes(repo), hasLength(1));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(writes(repo), hasLength(2));
    expect(find.text('Entrou às 16:12'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sem conexão nada muda e repetir usa a mesma chave', (
    tester,
  ) async {
    final repo = wedding();
    await open(tester, repo);
    repo.network = true;
    await tapOn(tester, enter('Marcos'));
    expect(find.textContaining('Sem conexão'), findsOneWidget);
    expect(find.text('Família Souza'), findsOneWidget);
    repo.network = false;
    await tapOn(tester, enter('Marcos'));
    final keys = writes(repo).map((w) => w['headers']['Idempotency-Key']);
    expect(keys, hasLength(2));
    expect(keys.toSet(), hasLength(1));
    expect(find.text('Entrou às 16:12'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('quem já entrou por outra portaria é avisado com o horário', (
    tester,
  ) async {
    final repo = wedding();
    await open(tester, repo);
    final marcos = (repo.parties.first['guests'] as List).first['id'];
    repo.arrivals['$marcos:$ceremonyId'] = '2027-05-15T18:47:00Z';
    await tapOn(tester, enter('Marcos'));
    expect(find.text('Marcos já tinha entrado às 15:47.'), findsOneWidget);
    // The other door keeps the numbers moving without anyone touching it.
    final tia = (repo.parties.last['guests'] as List).first['id'];
    repo.arrivals['$tia:$ceremonyId'] = '2027-05-15T19:00:00Z';
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desfazer pede confirmação', (tester) async {
    final repo = wedding();
    await open(tester, repo);
    await tapOn(tester, enter('Marcos'));
    await tapOn(tester, find.byTooltip('Desfazer a entrada de Marcos'));
    expect(writes(repo), hasLength(1));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Desfazer entrada'));
    expect(writes(repo).last['path'], endsWith('/arrivals/undo'));
    expect(find.text('Entrada desfeita.'), findsOneWidget);
    expect(enter('Marcos'), findsOneWidget);
    expect(
      find.text('Faltam chegar 2 pessoas que confirmaram'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('busca, momento fechado e quem não está na lista', (
    tester,
  ) async {
    final repo = wedding();
    await open(tester, repo);
    expect(repo.calls.last['query'], containsPair('moment_id', ceremonyId));
    await tester.enterText(find.byType(TextField), 'lúcia');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Família Souza'), findsNothing);
    await tester.enterText(find.byType(TextField), 'penetra');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ninguém com “penetra”'), findsOneWidget);
    expect(find.text('Colocar na lista'), findsOneWidget);
    await tapOn(tester, find.byTooltip('Limpar busca'));
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Festa'));
    expect(repo.calls.last['query'], containsPair('moment_id', partyMomentId));
    expect(find.text('Entrou'), findsNothing);
    expect(find.textContaining('A portaria está fechada'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rolê sem lista recebe contas confirmadas e códigos', (
    tester,
  ) async {
    final repo = OrganizerFixture()
      ..accounts.add({'id': ana, 'name': 'Ana Melo', 'handle': 'anamelo'});
    await open(tester, repo);
    expect(find.text('Confirmou presença · @anamelo'), findsOneWidget);
    expect(repo.calls.last['query'], isNot(contains('moment_id')));
    await tapOn(tester, find.byTooltip('Conferir código'));
    repo.refuse = const ExperienceIssue('checkin_code_expired', status: 409);
    await tester.enterText(
      find.widgetWithText(TextField, 'Código').last,
      'ABCD-EFGH-IJKL-MNOP',
    );
    await tester.pump();
    await tapOn(tester, find.text('Confirmar entrada'));
    expect(find.textContaining('O código expirou'), findsOneWidget);
    repo.refuse = null;
    await tapOn(tester, find.text('Confirmar entrada'));
    expect(find.text('Ana Melo entrou.'), findsOneWidget);
    expect(find.text('Entrou às 16:20 · @anamelo'), findsOneWidget);
    await tapOn(tester, find.byTooltip('Desfazer a entrada de Ana Melo'));
    await tapOn(tester, find.widgetWithText(FilledButton, 'Desfazer entrada'));
    expect(writes(repo).last['body'], {'user_id': ana});
    await tapOn(tester, enter('Ana Melo'));
    expect(writes(repo).last['body'], {'user_id': ana});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('só acompanha não marca; bloqueado não entra; fundo limpa', (
    tester,
  ) async {
    final repo = wedding()..role = 'VIEWER';
    final container = await open(tester, repo);
    expect(find.text('Marcos'), findsOneWidget);
    expect(find.text('Entrou'), findsNothing);
    expect(find.byTooltip('Conferir código'), findsNothing);
    repo.role = 'DOOR';
    (repo.parties.last['guests'] as List).first['blocked'] = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('Marcos'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(enter('Marcos'), findsOneWidget);
    expect(find.textContaining('Entrada bloqueada'), findsOneWidget);
    expect(enter('Tia Lúcia'), findsNothing);
    container.read(authControllerProvider).lifecycle(false);
    await tester.pumpWidget(const SizedBox());
  });
}
