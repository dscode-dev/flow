import 'package:flow_mobile/core/auth/auth_state.dart';
import 'package:flow_mobile/core/navigation/router.dart';
import 'package:flow_mobile/features/experiences/domain/experience_issue.dart';
import 'package:flow_mobile/features/organizer/organizer_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/experience_fakes.dart';
import 'support/organizer_fakes.dart';

const event = '/experiences/$experienceId';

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

Finder field(String label) => find.widgetWithText(TextField, label);
Map<String, dynamic> lastWrite(OrganizerFixture repo) =>
    repo.calls.lastWhere((c) => c['method'] != 'GET');

void main() {
  group('regras de apresentação', () {
    test('lista colada perde marcadores e linhas vazias, não os nomes', () {
      expect(
        parseNames(
          '1. Tia Lúcia\n2) João  Pedro\r\n\n - Zé\n• Ana-Maria\n3M Eventos\n  ',
        ),
        ['Tia Lúcia', 'João Pedro', 'Zé', 'Ana-Maria', '3M Eventos'],
      );
    });
    test('mensagem do convite usa singular, plural e prazo', () {
      final repo = OrganizerFixture();
      final one = Party.fromJson(repo.addParty('Zé', ['Zé']));
      final many = Party.fromJson(
        repo.addParty('Família Souza', ['Marcos', 'Rita'])
          ..['respond_by'] = '2027-04-10T15:00:00Z',
      );
      final a = inviteText(title: 'Praia', party: one, url: 'https://x/#t');
      final b = inviteText(title: 'Praia', party: many, url: 'https://x/#t');
      expect(a, contains('Tem um convite pra você: Praia'));
      expect(a, isNot(contains(' até ')));
      expect(b, contains('Vejam os detalhes e respondam até 10/04'));
      expect(b, endsWith('https://x/#t'));
    });
    test('novo momento entra entre os vizinhos pelo horário', () {
      final repo = OrganizerFixture();
      EventMoment at(String hour, int position, {bool main = false}) =>
          EventMoment.fromJson({
            ...repo.moment(ceremonyId, 'x', main: main, position: position),
            'starts_at': '2027-05-15T$hour:00:00Z',
          });
      final all = [at('19', 0, main: true), at('20', 10), at('23', 20)];
      DateTime hour(int h) => DateTime.utc(2027, 5, 15, h);
      expect(positionFor(hour(21), all), 15);
      expect(positionFor(hour(18), all), 5);
      expect(positionFor(DateTime.utc(2027, 5, 16), all), 30);
      expect(positionFor(null, all), 30);
      expect(positionFor(hour(21), const []), 10);
    });
    test('datas no fuso do evento, inclusive virando a noite', () {
      expect(
        whenLabel(
          DateTime.utc(2027, 5, 15, 22),
          DateTime.utc(2027, 5, 16, 5),
          'America/Recife',
        ),
        'sáb, 15/05/2027, 19:00 às 02:00',
      );
      expect(whenLabel(null, null, 'America/Recife'), 'Data a definir');
      expect(guessZone(const Duration(hours: -4)), 'America/Manaus');
      expect(guessZone(const Duration(hours: -3)), 'America/Sao_Paulo');
    });
    test('rotas da organização são internas e exigem identificadores', () {
      for (final path in [
        '/guests',
        '/guests/new',
        '/guests/names',
        '/guests/$ceremonyId',
        '/guests/$ceremonyId/edit',
        '/team',
        '/moments',
        '/door',
        '/reschedule',
      ]) {
        expect(isExperiencePath('$event$path'), true, reason: path);
      }
      for (final path in ['/guests/x', '/guests/new/edit', '/team/x']) {
        expect(isExperiencePath('$event$path'), false, reason: path);
      }
    });
  });

  testWidgets('do primeiro nome ao WhatsApp, com o convite certo', (
    tester,
  ) async {
    final repo = OrganizerFixture();
    final launched = <Uri>[];
    await mountOrganizer(tester, repo, event, launched: launched);
    await tapOn(tester, find.text('Convidados'));
    expect(find.textContaining('começa com um nome'), findsOneWidget);
    await tapOn(tester, find.text('Adicionar'));
    await tapOn(tester, find.text('Um convite'));
    await tapOn(tester, find.text('Salvar convite'));
    expect(find.text('Escreva o nome.'), findsOneWidget);
    await tester.enterText(field('Nome'), 'Marcos');
    await tapOn(tester, find.text('Mais alguém neste convite'));
    await tester.enterText(field('Nome da 2ª pessoa'), 'Rita');
    await tapOn(tester, find.byTooltip('Mais um acompanhante'));
    await tapOn(tester, find.text('Mais detalhes'));
    await tester.ensureVisible(field('Nome do convite'));
    await tester.enterText(field('Nome do convite'), 'Família Souza');
    await tester.ensureVisible(field('WhatsApp'));
    await tester.enterText(field('WhatsApp'), '999');
    await tapOn(tester, find.text('Salvar convite'));
    expect(find.textContaining('Inclua o DDD'), findsOneWidget);
    await tester.enterText(field('WhatsApp'), '+55 81 99999-0000');
    await tapOn(tester, find.text('Salvar convite'));
    final saved = lastWrite(repo)['body'] as Map;
    expect(saved['seats'], 3);
    expect(saved['label'], 'Família Souza');
    expect((saved['guests'] as List).map((g) => g['name']), ['Marcos', 'Rita']);
    // The new invitation opens ready to be sent.
    expect(find.text('Enviar pelo WhatsApp'), findsOneWidget);
    await tapOn(tester, find.text('Enviar pelo WhatsApp'));
    final uri = launched.single;
    expect(uri.scheme, 'whatsapp');
    expect(uri.queryParameters['phone'], '5581999990000');
    expect(
      uri.queryParameters['text'],
      allOf(
        contains('Família Souza'),
        contains('Casamento da Bia e do Caio'),
        endsWith('https://flow.example/convite#fi_segredo'),
      ),
    );
    expect(uri.toString(), isNot(contains('+')));
    // The credential never stays on screen.
    expect(find.textContaining('fi_segredo'), findsNothing);
    await tapOn(tester, find.byType(BackButton));
    expect(find.text('Família Souza'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sem WhatsApp copia; sem endereço público não inventa um', (
    tester,
  ) async {
    final repo = OrganizerFixture();
    final p = repo.addParty('Zé', ['Zé']);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await mountOrganizer(
      tester,
      repo,
      '$event/guests/${p['id']}',
      launches: false,
    );
    await tapOn(tester, find.text('Enviar pelo WhatsApp'));
    expect(find.textContaining('Não encontrei o WhatsApp'), findsOneWidget);
    expect(copied, contains('fi_segredo'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rascunho monta a lista mas não oferece envio', (tester) async {
    final repo = OrganizerFixture()..draft = true;
    final p = repo.addParty('Zé', ['Zé']);
    await mountOrganizer(tester, repo, '$event/guests/${p['id']}');
    expect(find.text('Enviar pelo WhatsApp'), findsNothing);
    expect(find.textContaining('Publique o evento'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('anota a resposta de quem ligou e atualiza os totais', (
    tester,
  ) async {
    final repo = OrganizerFixture()
      ..moments.addAll([
        OrganizerFixture().moment(ceremonyId, 'Cerimônia', main: true),
        OrganizerFixture().moment(partyMomentId, 'Festa', position: 10),
      ]);
    final p = repo.addParty('Família Souza', ['Marcos', 'Rita']);
    await mountOrganizer(tester, repo, '$event/guests');
    expect(find.text('Cerimônia: 2 sem resposta'), findsOneWidget);
    await tapOn(tester, find.text('Família Souza'));
    await tapOn(tester, find.text('Anotar'));
    expect(find.text('O que Marcos respondeu?'), findsOneWidget);
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Vai'));
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Não vai').last);
    await tapOn(tester, find.text('Salvar resposta'));
    final body = lastWrite(repo)['body'] as Map;
    expect(((body['guests'] as List).single['answers'] as List), hasLength(2));
    expect(find.textContaining('anotado pela equipe'), findsWidgets);
    await tapOn(tester, find.byType(BackButton));
    expect(find.text('Cerimônia: 1 vai · 1 sem resposta'), findsOneWidget);
    expect(find.text('Festa: 1 não vai · 1 sem resposta'), findsOneWidget);
    expect(p['id'], isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('busca e filtros vão ao servidor', (tester) async {
    final repo = OrganizerFixture()
      ..addParty('Lúcia', ['Lúcia'], answers: {'Lúcia': 'GOING'})
      ..addParty('Zé', ['Zé'], group: 'Trabalho');
    await mountOrganizer(tester, repo, '$event/guests');
    await tester.enterText(field('Buscar pelo nome'), 'lúc');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Zé'), findsNothing);
    expect((repo.calls.last['query'] as Map)['search'], 'lúc');
    await tapOn(tester, find.byTooltip('Limpar busca'));
    await tapOn(tester, find.widgetWithText(ChoiceChip, 'Sem resposta'));
    expect(find.text('Zé'), findsOneWidget);
    expect(find.text('Lúcia'), findsNothing);
    await tapOn(tester, find.widgetWithText(FilterChip, 'Trabalho'));
    expect((repo.calls.last['query'] as Map)['group'], 'Trabalho');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('lista grande vai em partes e guarda o que faltou', (
    tester,
  ) async {
    final repo = OrganizerFixture();
    await mountOrganizer(tester, repo, '$event/guests/names');
    final names = [for (var i = 0; i < 130; i++) 'Pessoa $i'];
    await tester.enterText(field('Nomes'), names.join('\n'));
    await tester.pump();
    repo.network = true;
    await tapOn(tester, find.text('Criar 130 convites'));
    expect(repo.parties, isEmpty);
    expect(find.textContaining('Sem conexão'), findsOneWidget);
    final first = (lastWrite(repo)['headers'] as Map)['Idempotency-Key'];
    repo.network = false;
    await tapOn(tester, find.text('Criar 130 convites'));
    final writes = repo.calls.where((c) => c['method'] == 'POST').toList();
    expect(writes, hasLength(3));
    expect((writes[1]['headers'] as Map)['Idempotency-Key'], first);
    expect((writes[1]['body'] as Map)['names'], hasLength(100));
    expect((writes[2]['body'] as Map)['names'], hasLength(30));
    expect(repo.parties, hasLength(130));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('editar mantém respostas, avisa ao tirar alguém e usa a versão', (
    tester,
  ) async {
    final repo = OrganizerFixture();
    final p = repo.addParty(
      'Casal',
      ['Ana', 'Caio'],
      answers: {'Ana': 'GOING', 'Caio': 'GOING'},
    );
    await mountOrganizer(tester, repo, '$event/guests/${p['id']}');
    await tapOn(tester, find.byTooltip('Mais ações do convite'));
    await tapOn(tester, find.text('Editar convite'));
    expect(find.widgetWithText(TextField, 'Ana'), findsOneWidget);
    await tapOn(tester, find.byTooltip('Tirar 2ª pessoa do convite'));
    await tapOn(tester, find.text('Salvar mudanças'));
    expect(find.text('Tirar Caio?'), findsOneWidget);
    await tapOn(tester, find.text('Tirar do convite'));
    final write = lastWrite(repo);
    expect((write['headers'] as Map)['If-Match'], '"1"');
    expect((write['headers'] as Map)['Idempotency-Key'], isNotNull);
    expect((p['guests'] as List).single['replies'], isNotEmpty);
    expect(find.text('Resposta'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sair do formulário preenchido pede confirmação', (tester) async {
    final repo = OrganizerFixture()..addParty('Zé', ['Zé']);
    final container = await mountOrganizer(tester, repo, '$event/guests');
    await tapOn(tester, find.text('Adicionar'));
    await tapOn(tester, find.text('Um convite'));
    await tester.enterText(field('Nome'), 'Lia');
    await tester.pump();
    // Going to another app and back keeps what was typed and still saves.
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
      await tester.pumpAndSettle();
    }
    expect(find.widgetWithText(TextField, 'Lia'), findsOneWidget);
    await tapOn(tester, find.byType(BackButton));
    expect(find.text('Sair sem salvar?'), findsOneWidget);
    await tapOn(tester, find.text('Voltar'));
    await tapOn(tester, find.text('Salvar e adicionar outro'));
    expect(repo.parties, hasLength(2));
    expect(find.widgetWithText(TextField, 'Lia'), findsNothing);
    await tapOn(tester, find.byType(BackButton));
    expect(find.text('Lia'), findsOneWidget);
    container.read(authControllerProvider).lifecycle(false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('remover convite confirma e volta para a lista', (tester) async {
    final repo = OrganizerFixture()
      ..addParty('Zé', ['Zé'])
      ..addParty('Lia', ['Lia']);
    await mountOrganizer(tester, repo, '$event/guests');
    await tapOn(tester, find.text('Zé'));
    await tapOn(tester, find.byTooltip('Mais ações do convite'));
    await tapOn(tester, find.text('Remover convite'));
    expect(find.textContaining('Não dá para desfazer'), findsOneWidget);
    await tapOn(tester, find.widgetWithText(FilledButton, 'Remover convite'));
    expect(find.text('Lia'), findsOneWidget);
    expect(find.text('Zé'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('equipe: chama, muda papel e explica recusa', (tester) async {
    final repo = OrganizerFixture();
    await mountOrganizer(tester, repo, '$event/team');
    await tapOn(tester, find.text('Chamar alguém'));
    await tester.enterText(field('@ da pessoa no Flow'), '@lia');
    await tester.pump();
    await tapOn(tester, find.text('Recebe na entrada'));
    await tapOn(tester, find.text('Chamar'));
    expect(lastWrite(repo)['body'], {'handle': '@lia', 'role': 'DOOR'});
    expect(find.textContaining('Ainda não aceitou'), findsOneWidget);
    await tapOn(tester, find.byTooltip('Ações de Lia Prado'));
    await tapOn(tester, find.text('Mudar o papel'));
    await tapOn(tester, find.text('Organiza junto'));
    await tapOn(tester, find.text('Salvar papel'));
    expect(repo.team.single['role'], 'HOST');
    repo.refuse = const ExperienceIssue('invitation_unavailable', status: 404);
    await tapOn(tester, find.text('Chamar alguém'));
    await tester.enterText(field('@ da pessoa no Flow'), 'ninguem');
    await tester.pump();
    await tapOn(tester, find.text('Chamar'));
    expect(find.textContaining('Confira o @ dela'), findsOneWidget);
    expect(find.text('Lia Prado'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('quem só acompanha vê a lista sem nenhuma ação', (tester) async {
    final repo = OrganizerFixture()..role = 'VIEWER';
    final p = repo.addParty('Zé', ['Zé']);
    await mountOrganizer(tester, repo, event);
    await tester.scrollUntilVisible(
      find.text('Organização'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Mudar data ou local'), findsNothing);
    await tapOn(tester, find.text('Convidados'));
    expect(find.text('Adicionar'), findsNothing);
    await tapOn(tester, find.text('Zé'));
    expect(find.text('Anotar'), findsNothing);
    expect(find.text('Enviar pelo WhatsApp'), findsNothing);
    expect(find.byTooltip('Mais ações do convite'), findsNothing);
    expect(p, isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('quem não é da equipe não vê o painel', (tester) async {
    final repo = OrganizerFixture()..role = '';
    await mountOrganizer(tester, repo, event);
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Organização'), findsNothing);
    expect(find.textContaining('perdeu o acesso'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chamado da equipe aparece na agenda e entra', (tester) async {
    final repo = OrganizerFixture()
      ..teams.add({
        'experience_id': experienceId,
        'title': 'Casamento da Bia e do Caio',
        'status': 'DRAFT',
        'starts_at': null,
        'timezone': null,
        'role': 'MANAGER',
        'state': 'INVITED',
        'version': 1,
      });
    final container = await mountOrganizer(tester, repo, '/agenda');
    await tapOn(tester, find.text('Convites'));
    expect(find.text('Chamaram você: cuida da lista'), findsOneWidget);
    await tapOn(tester, find.text('Ajudar'));
    expect(find.text('Chamaram você: cuida da lista'), findsNothing);
    container.read(routerProvider).go('/experiences');
    await tester.pumpAndSettle();
    expect(find.text('Cuida da lista'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('programação cria um momento e protege o principal', (
    tester,
  ) async {
    final repo = OrganizerFixture();
    await mountOrganizer(tester, repo, '$event/moments');
    await tapOn(tester, find.text('Novo momento'));
    await tester.enterText(field('Nome'), 'Festa');
    await tester.pump();
    await tester.ensureVisible(field('Nome do local'));
    await tester.enterText(field('Nome do local'), 'Clube Náutico');
    await tapOn(tester, find.text('Salvar'));
    final body = lastWrite(repo)['body'] as Map;
    expect(body['title'], 'Festa');
    expect(body['starts_at'], isNull);
    expect(body['timezone'], isNull);
    expect(find.textContaining('Principal: usa a data'), findsOneWidget);
    await tapOn(tester, find.byTooltip('Ações de Encontro'));
    expect(find.text('Remover'), findsNothing);
    await tapOn(tester, find.text('Mudar o nome'));
    await tester.enterText(field('Nome'), 'Cerimônia');
    await tester.pump();
    await tapOn(tester, find.text('Salvar'));
    final rename = lastWrite(repo);
    expect(rename['method'], 'PUT');
    expect(rename['body'], {'title': 'Cerimônia', 'position': 0});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('mudar o local solta o ponto antigo e pede nova confirmação', (
    tester,
  ) async {
    final repo = OrganizerFixture()..addParty('Zé', ['Zé']);
    await mountOrganizer(tester, repo, event);
    await tapOn(tester, find.text('Mudar data ou local'));
    await tester.ensureVisible(field('Nome do local'));
    await tester.enterText(field('Nome do local'), 'Clube Náutico');
    await tapOn(tester, find.text('Salvar mudança'));
    final write = lastWrite(repo);
    expect((write['headers'] as Map)['If-Match'], '"7"');
    final body = write['body'] as Map;
    expect(body['venue_name'], 'Clube Náutico');
    expect(body['location'], isNull);
    expect(body['ask_reconfirmation'], true);
    expect(body['starts_at'], '2027-05-15T19:00:00.000Z');
    expect(find.text('Experiência'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('telas cabem em 320 px com letra grande', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repo = OrganizerFixture()
      ..capacity = 100
      ..moments.addAll([
        OrganizerFixture().moment(
          ceremonyId,
          'Cerimônia religiosa',
          main: true,
        ),
        OrganizerFixture().moment(partyMomentId, 'Festa', position: 10),
      ]);
    final p = repo.addParty(
      'Família Albuquerque de Vasconcelos',
      ['Maria Eduarda', 'Rita'],
      extra: 1,
      phone: '+5581999990000',
      answers: {'Rita': 'MAYBE'},
    );
    repo.team.add({
      'user_id': otherUser,
      'display_name': 'Lia Prado de Albuquerque',
      'handle': 'lia',
      'role': 'MANAGER',
      'state': 'INVITED',
      'version': 1,
    });
    final container = await mountOrganizer(tester, repo, '$event/guests');
    for (final path in [
      '/guests/new',
      '/guests/names',
      '/guests/${p['id']}',
      '/guests/${p['id']}/edit',
      '/team',
      '/moments',
      '/door',
      '/reschedule',
      '',
    ]) {
      container.read(routerProvider).go('$event$path');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: path);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
