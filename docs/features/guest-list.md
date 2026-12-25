# Lista de convidados, momentos e equipe

[ADR0015](../decisions/0015-guest-list-moments-team.md) explica o porquê, os papéis e a segurança do link. Implementação em `internal/participation` (`team.go`, `moments.go`, `guests.go`, `guest_link.go`) e `internal/experiences` (data a definir, mudança de agenda). Migration 00012. Sem serviço, fornecedor ou variável de ambiente novos. Telas Flutter e página web do convite ainda não existem.

## Do convite à resposta

1. O criador cria o evento. PRIVATE pode ser publicado só com título; data e local ficam a definir.
2. Chama quem ajuda (`/team`) e cada pessoa aceita. O rascunho já é visível para a equipe.
3. Monta os convites: basta um nome. Família, lugares extras, contato, prazo e momentos são opcionais.
4. Com o evento publicado, obtém o link do convite e envia por fora do Flow.
5. O convidado abre e responde sem conta, por pessoa e por momento. Quem não usa o link responde pela equipe.
6. Se a data ou o local mudar, `/reschedule` registra a mudança e pode pedir nova confirmação.
7. Quem quiser cria conta e assume o próprio nome; passa a ter agenda, espaço do evento e chat.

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
| POST `/guest-list/parties`, PUT `/parties/{partyId}`, POST `/parties/{partyId}/{remove,replies}` | Criador, HOST, MANAGER |
| GET `/parties/{partyId}/link`, POST `/parties/{partyId}/link/rotate` | Criador, HOST, MANAGER |
| GET `/guest-invite`, POST `/guest-invite/replies` | Quem tem o link, sem conta (`Invite-Token`) |
| POST `/guest-invite/claim` | Quem tem o link, com conta |

## Regras que costumam gerar dúvida

- PUT de convite é substituição completa: quem não vier na lista sai, com suas respostas. Quem fica (mesmo `id`) mantém a resposta.
- Resposta é parcial: só muda quem foi enviado. Lugares liberados na mesma requisição já valem para ela.
- Pelo link só se renomeia acompanhante informado pelo próprio convite.
- Só GOING no momento principal ocupa lugar do evento. Outros momentos não têm limite próprio.
- Conta removida pelo organizador não volta pelo link; a equipe pode recolocá-la respondendo por ela. Para retirar o nome da lista, remova-o do convite.
- Cancelado, o link informa só o cancelamento. Remover convite continua possível depois do evento.

## Limites

20 momentos, 30 pessoas na equipe, 5.000 convidados por evento, 50 lugares por convite. Escritas pelo link usam `PARTICIPATION_MUTATION_MINUTE` por convite; leituras, o limite por origem do Identity. Medição local com 5.000 convidados em 2 momentos: 6 a 17 ms por consulta no PostgreSQL, sem carga concorrente; não substitui teste de carga.

`make experiences-maintenance` também expurga auditoria da lista e histórico de mudanças após 180 dias.

## Testes

`internal/experiences/integration/guest_list_test.go`, com PostgreSQL e contrato reais: o casamento de ponta a ponta, o papo na praia, disputa da última vaga entre conta e link, e credencial/entrada inválida. Rodam em `make experiences-test`.
