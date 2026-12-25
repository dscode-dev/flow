# ADR 0015 — Lista de convidados, momentos e equipe

Status: backend, página web do convite e telas Flutter implementados. Data: 25/12/2026. Complementa ADR0009 e ADR0011, que continuam válidos para quem participa com a própria conta.

## Problema

O Flow deve servir para organizar qualquer encontro, do papo na praia ao casamento. Até aqui um convidado era sempre uma conta existente, convidada uma a uma por @handle, com validade máxima de 7 dias; o evento tinha um único local/horário, um único responsável, e agenda/local ficavam imutáveis após publicar. Nada disso acomoda uma avó sem aplicativo, uma família com quatro lugares, cerimônia e festa em lugares diferentes, a mãe que ajuda a organizar ou uma troca de salão.

Critério de aceite: a mesma base atende o caso mais exigente (casamento) sem impor nada ao mais simples (papo na praia). Um evento que não usa lista, momentos ou equipe não cria nenhuma linha nova e se comporta como antes.

## Modelo

Tudo pertence ao módulo Participation, dono de presença, capacidade e elegibilidade. Sem serviço novo.

- **Equipe** (`participation.team`): conta + papel por Experience. Precisa aceitar.
- **Momento** (`participation.moments`): parte do evento com nome, horário e local próprios. O principal é criado no primeiro uso da lista e **não copia** agenda/local: usa sempre os da Experience.
- **Convite** (`participation.parties`): uma pessoa, casal ou família. Tem nome, grupo livre ("Noiva", "Trabalho"), lugares, contato opcional, prazo de resposta e os momentos para os quais vale.
- **Convidado** (`participation.guests`): pessoa do convite. Só o nome é obrigatório; conta é opcional e pode ser vinculada depois.
- **Resposta** (`participation.replies`): uma por convidado e momento. Sem linha = sem resposta. GOING, MAYBE ou DECLINED.

Lugares menos pessoas nomeadas = acompanhantes que o próprio convite pode informar. "Rafa e acompanhante" é um convite com 2 lugares e 1 nome.

## Papéis

| Capacidade | OWNER | HOST | MANAGER | DOOR | VIEWER |
| --- | --- | --- | --- | --- | --- |
| Ver o evento, inclusive rascunho | sim | sim | sim | sim | sim |
| Ver nomes e respostas | sim | sim | sim | sim | sim |
| Ver contatos | sim | sim | sim | não | não |
| Editar lista, responder por alguém, gerar link | sim | sim | sim | não | não |
| Criar e editar momentos | sim | sim | não | não | não |
| Mudar data e local | sim | sim | não | não | não |
| Gerir equipe | sim | sim, exceto HOST | não | não | não |
| Marcar chegada na portaria (ADR0016) | sim | sim | sim | sim | não |
| Publicar, cancelar, arquivar, editar textos/capa, configurar vagas, aprovar solicitações | sim | não | não | não | não |

OWNER é o criador e não ocupa linha. INVITED já permite ler o evento, para a pessoa decidir, mas não a lista. Bloqueio contextual vence qualquer papel e o remove. Um papel não confirma presença nem abre Event Space/Chat, que continuam exigindo CONFIRMED.

## Link do convite

O convidado responde sem conta. O link leva uma credencial do convite, enviada pelo cliente no cabeçalho `Invite-Token`, nunca em caminho ou query, para não cair em logs, histórico ou Referer. A página web a recebe no fragmento (`#`) da URL, que o navegador não envia ao servidor.

A página é servida pela própria API em `/convite` (`internal/guestweb`): mesma origem, portanto sem CORS nem serviço novo, e sem framework, fonte, script ou medição de terceiros. A prévia do link no WhatsApp é genérica de propósito: o servidor não sabe de qual convite se trata.

A credencial é derivada: ID do convite + HMAC-SHA256 com separação de domínio sobre ID e `link_version`. Nada secreto é gravado. Por ser derivada, copiar o link outra vez devolve o mesmo, sem invalidar o que já foi enviado no WhatsApp; trocar o link incrementa `link_version` e invalida os anteriores. Consequência: rotacionar `IDENTITY_HMAC_KEY` invalida todos os links, o que exige reenvio.

O link é ao portador: quem o recebe responde por todo aquele convite, e só por ele. Mostra título, descrição, anfitrião, momentos daquele convite e as pessoas dele. Não mostra outros convidados, total da lista, contatos, grupo, IDs de conta ou quem é da equipe. Rascunho, moderação, criador indisponível e convite removido respondem 404 uniforme. Evento cancelado informa só o cancelamento.

Após o prazo o link continua mostrando o convite, mas não aceita resposta (`reply_deadline_passed`); a equipe ainda pode responder pela pessoa. Isto substitui a validade de 7 dias, mantida apenas nos convites por @handle.

## Vínculo com conta

Com o link e a sessão, a pessoa assume seu nome na lista. A partir daí resposta ao momento principal e participação andam juntas: GOING ⇄ CONFIRMED, o resto ⇄ CANCELLED. A sincronização ocorre na mesma transação, nos dois sentidos, e por isso o convidado com conta passa a ter Agenda, Event Space, Chat e check-in já existentes. Uma conta ocupa no máximo um nome por evento. Criador e pessoa bloqueada ou removida não assumem convite. Uma remoção decidida pelo organizador também não é desfeita pelo link; a equipe pode desfazê-la respondendo pela pessoa.

## Capacidade

`participation.occupied` é a única definição de lugar ocupado: participantes CONFIRMED + convidados GOING no momento principal que não sejam contas já CONFIRMED. MAYBE não ocupa. A mesma função alimenta contagem, triggers de vaga e redução de capacidade; uma pessoa vinculada nunca conta duas vezes. Continua havendo um só ponto de serialização: a linha da Experience.

## Data a definir e mudanças

Experience PRIVATE pode ser publicada só com título, para avisar antes de fechar data e lugar; se houver início, precisa ter fim e fuso, e pode começar em até 5 anos. PUBLIC e UNLISTED mantêm todas as exigências do ADR0009, porque descoberta, Radar e Home dependem de data e ponto.

`POST /experiences/{id}/reschedule` troca data e/ou local de um evento publicado. O PUT continua recusando esses campos (`protected_attributes`), para que a mudança seja sempre uma intenção explícita. Grava histórico em `experiences.changes`, incrementa versão e emite `experience.rescheduled`. Com `ask_reconfirmation`, respostas GOING/MAYBE do momento principal ficam marcadas para reconfirmar, sem perder a resposta nem o lugar. PUBLIC/UNLISTED não podem voltar a "a definir".

## Dados pessoais

Convidado é um terceiro que não abriu conta. Guarda-se nome, faixa ADULT/CHILD e, por convite, contato opcional; sem idade, documento, endereço ou dado de saúde. Restrição alimentar ficou **fora** desta etapa de propósito, por poder revelar saúde: exige acesso e retenção próprios. Auditoria e eventos levam apenas IDs, versão e estado. Remover convite ou convidado apaga nome, contato e respostas imediatamente. Apagar a lista algum tempo após o evento e permitir que o próprio convidado peça exclusão ainda dependem de definição de prazo por Produto/Privacidade.

## Limites conhecidos

- Nenhum aviso é enviado: o relay da outbox não existe. A equipe envia o link por fora.
- Limite por origem do Identity (60/min por IP) também vale para o link; muitas pessoas na mesma rede podem atingi-lo.
- Chegada de convidado sem conta: resolvida no ADR0016. Importação em lote, exportação, perguntas, tarefas e mesas são etapas seguintes.
- Aplicativo atual não mostra nada disso ainda e não publica PRIVATE sem data.
