# Lista de convidados, momentos e equipe

[ADR0015](../decisions/0015-guest-list-moments-team.md) explica o porquê, os papéis e a segurança do link; [ADR0016](../decisions/0016-door-arrivals.md), a portaria. Implementação em `internal/participation` (`team.go`, `moments.go`, `guests.go`, `guest_link.go`, `door.go`) e `internal/experiences` (data a definir, mudança de agenda). Migrations 00012, 00013 (busca sem acento) e 00014 (chegadas). Página do convite em `internal/guestweb`; telas de quem organiza em `apps/mobile/lib/features/organizer`. Sem serviço ou fornecedor novo.

## Do convite à resposta

1. O criador cria o evento. PRIVATE pode ser publicado só com título; data e local ficam a definir.
2. Chama quem ajuda (`/team`) e cada pessoa aceita. O rascunho já é visível para a equipe.
3. Monta os convites: basta um nome. Família, lugares extras, contato, prazo e momentos são opcionais.
4. Com o evento publicado, obtém o link do convite e envia por fora do Flow.
5. O convidado abre e responde sem conta, por pessoa e por momento. Quem não usa o link responde pela equipe.
6. Se a data ou o local mudar, `/reschedule` registra a mudança e pode pedir nova confirmação.
7. No dia, quem recebe marca as entradas na Portaria, pelo nome.
8. Quem quiser cria conta e assume o próprio nome; passa a ter agenda, espaço do evento e chat.

Um evento que não usa a lista não cria linha nenhuma nela e funciona como antes.

## Operações

Todas em `/v1`, no-store e com o envelope de erro padrão. Escritas exigem `Idempotency-Key`, exceto `/reschedule` (If-Match) e `/guest-invite/claim` (naturalmente idempotente). Sem permissão responde 404 uniforme.

| Operação | Quem |
| --- | --- |
| POST `/experiences/{id}/reschedule` | Criador, HOST |
| GET `/experiences/{id}/changes` | Quem pode ler o evento |
| GET `/me/teams` | A própria conta |
| GET `/experiences/{id}/team` | Equipe ativa |
| POST `/experiences/{id}/team`, `/team/{userId}/role`, `/team/{userId}/remove` | Criador e HOST (só o criador mexe em HOST); qualquer um pode sair |
| POST `/experiences/{id}/team/{accept,decline}` | A pessoa chamada |
| GET `/experiences/{id}/moments` | Equipe ativa |
| POST `/experiences/{id}/moments`, PUT `/moments/{momentId}`, POST `/moments/{momentId}/remove` | Criador, HOST |
| GET `/experiences/{id}/guest-list`, `/guest-list/summary`, `/guest-list/parties/{partyId}` | Equipe ativa; contatos só para criador, HOST e MANAGER |
| POST `/guest-list/names` (até 100 nomes, um convite para cada) | Criador, HOST, MANAGER |
| POST `/guest-list/parties`, PUT `/parties/{partyId}`, POST `/parties/{partyId}/{remove,replies}` | Criador, HOST, MANAGER |
| GET `/parties/{partyId}/link`, POST `/parties/{partyId}/link/rotate` | Criador, HOST, MANAGER |
| GET `/experiences/{id}/door`, `/door/summary` | Equipe ativa, sem contatos |
| POST `/experiences/{id}/door/arrivals`, `/door/arrivals/undo` | Criador, HOST, MANAGER, DOOR |
| GET `/guest-invite`, POST `/guest-invite/replies` | Quem tem o link, sem conta (`Invite-Token`) |
| POST `/guest-invite/claim` | Quem tem o link, com conta |

`GET /guest-list` aceita `search` (nome do convite ou de qualquer pessoa dele, sem diferenciar acento ou maiúscula), além de grupo, momento e resposta. `/summary` informa `can_edit` e `can_send`; o app usa isso para decidir o que mostrar, e o servidor continua conferindo cada escrita.

`/guest-list/names` é tudo ou nada: um nome inválido ou o limite do evento recusa o lote inteiro.

## Telas do app

No detalhe do evento, a equipe vê o painel **Organização**; quem não é da equipe não vê nada.

| Tela | O que faz |
| --- | --- |
| Convidados | Totais por momento, busca, filtros por resposta e grupo |
| Novo convite | Pessoa, família, acompanhantes sem nome, criança, momentos, contato, prazo e grupo |
| Colar nomes | Um nome por linha, em lotes de 100; se um lote falhar, os nomes que faltaram ficam no campo |
| Convite | Enviar pelo WhatsApp, copiar, e-mail, ver como convidado, trocar o link, anotar a resposta de quem ligou |
| Programação | Momentos com horário e local próprios |
| Equipe | Chamar por @, mudar papel, tirar, sair |
| Portaria | Busca sempre à mão, quem entrou e quem falta por momento, marcar um ou a família, quem veio a mais, desfazer, código de quem tem conta |
| Mudar data ou local | Altera evento publicado e pede nova confirmação |

- O Flow **não envia mensagem sozinho**. O botão abre o WhatsApp com o texto pronto e a pessoa toca em enviar. Sem WhatsApp no aparelho, o convite é copiado.
- O link é pedido ao servidor na hora do envio e não fica guardado nem aparece na tela. Dados de convidados saem da memória quando a conta muda ou o app vai para segundo plano; formulários em preenchimento são mantidos.
- Se a conexão cair ao salvar, repetir usa a mesma chave: não duplica convite.
- Chamados para a equipe aparecem em Agenda → Convites e em Minhas experiências.
- Sem `INVITE_PUBLIC_ORIGIN`, builds de desenvolvimento usam o endereço da API; em produção o app avisa que falta o endereço, em vez de enviar link quebrado.

Ainda não existe: portaria sem internet, leitura de QR code, marca de "convite já enviado", aviso automático de mudança e importação da agenda do telefone.

## Regras que costumam gerar dúvida

- PUT de convite é substituição completa: quem não vier na lista sai, com suas respostas. Quem fica (mesmo `id`) mantém a resposta.
- Resposta é parcial: só muda quem foi enviado. Lugares liberados na mesma requisição já valem para ela.
- Pelo link só se renomeia acompanhante informado pelo próprio convite.
- Só GOING no momento principal ocupa lugar do evento. Outros momentos não têm limite próprio.
- Conta removida pelo organizador não volta pelo link; a equipe pode recolocá-la respondendo por ela. Para retirar o nome da lista, remova-o do convite.
- Cancelado, o link informa só o cancelamento. Remover convite continua possível depois do evento.

## Portaria

- Aparece no painel Organização depois que o evento é publicado. Abre 3 h antes do início de cada momento e fecha 6 h depois do fim; fora disso mostra o registro, sem marcar.
- Marcar chegada não muda a resposta nem ocupa vaga. "Faltam chegar" conta só quem confirmou.
- Vários celulares podem receber ao mesmo tempo: vale a primeira marca e a segunda pessoa é avisada do horário. Os totais se atualizam a cada 30 s; a lista, ao buscar, filtrar ou puxar.
- "Entraram os N" não inclui quem tinha dito que não vem nem conta bloqueada; esses são tratados um a um.
- "Veio mais alguém" só aparece enquanto o convite tem lugar livre.
- Quem confirmou pela própria conta também aparece, mesmo em evento sem lista, e pode entrar pelo nome ou pelo código.
- **Precisa de internet.** Sem conexão nada é marcado; tentar de novo não duplica.

## Página do convite

`GET /convite`, aberta por `https://endereço/convite#credencial`. Arquivos em `backend/internal/guestweb/static`, embutidos no binário da API; HTML, CSS e JavaScript puros.

- Responde por pessoa e por momento, inclui acompanhante, altera depois, confirma de novo quando a data muda, abre o mapa e salva na agenda (`.ics`).
- Se a conexão cair no envio, as escolhas ficam na tela e o novo envio usa a mesma chave: nada é gravado duas vezes.
- Horários no fuso do evento; quem está em outro fuso vê essa indicação.
- Tem telas próprias para link trocado, prazo encerrado, evento lotado e cancelado.
- CSP permite só a própria origem. Sem cookies, medição ou armazenamento local. `noindex` e `no-referrer`.
- O mapa abre o Google Maps só quando a pessoa toca nele.

`INVITE_PUBLIC_ORIGIN` define o endereço público (HTTPS obrigatório em produção). Com ele, `/link` devolve também `url` pronta para enviar, e a prévia do link ganha imagem. Vazio, `url` é null.

Antes de produção: atrás de proxy ou balanceador, o limite por origem do Identity (`AUTH_ORIGIN_MINUTE`, 60/min) enxerga **um único IP para todos os convidados**, pois a API usa o endereço da conexão. É preciso tratar o endereço real do cliente com proxy confiável antes de enviar convites em volume.

A imagem de prévia é estática; se o desenho da capa mudar, gere outra em 1200×630.

## Limites

20 momentos, 30 pessoas na equipe, 5.000 convidados por evento, 50 lugares por convite. Escritas pelo link usam `PARTICIPATION_MUTATION_MINUTE` por convite; leituras, o limite por origem do Identity. Escritas da portaria têm 4× esse limite, por pessoa da equipe. Medição local com 5.000 convidados: 6 a 17 ms por consulta da lista (2 momentos) e 80 a 125 ms por consulta da portaria no PostgreSQL, sem carga concorrente; não substitui teste de carga.

`make experiences-maintenance` também expurga auditoria da lista e histórico de mudanças após 180 dias.

## Testes

`internal/experiences/integration/guest_list_test.go`, com PostgreSQL e contrato reais: o casamento de ponta a ponta, o papo na praia, disputa da última vaga entre conta e link, e credencial/entrada inválida. A portaria está em `door_test.go`: família em partes, duas portas ao mesmo tempo, papéis, janela, bloqueio e a mesma presença por código e por nome. Rodam em `make experiences-test`.

No app: `test/organizer_test.dart` e `test/door_test.dart` (telas, com servidor em memória) e `test/guest_list_contract_test.dart`, que usa os mesmos modelos contra Go, contrato e PostgreSQL reais em `make guest-list-mobile-contract FLUTTER=$PWD/flutterw`.
