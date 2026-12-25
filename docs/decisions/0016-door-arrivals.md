# ADR 0016 — Portaria: chegada de quem está na lista

Status: backend e tela Flutter implementados. Data: 25/12/2026. Complementa ADR0011 (check-in por código, que continua válido) e ADR0015 (lista, momentos e equipe).

## Problema

O check-in existente só atende quem tem conta: a pessoa gera um código e o criador digita. Numa lista de casamento a maioria não tem conta, chega em família, às vezes com alguém a mais, e quem recebe na porta não é quem criou o evento. O papel DOOR só consultava a lista.

## Decisão

A chegada é um fato próprio, `participation.arrivals`, por convidado e momento, no módulo Participation. Sem serviço novo.

- **Não é resposta.** Marcar a chegada de quem disse que não viria, ou não respondeu, não muda a resposta nem ocupa lugar da capacidade. O histórico mostra as duas coisas: o que a pessoa disse e o que aconteceu.
- **Vale a primeira marca.** Dois celulares na mesma porta não geram erro: a segunda marca devolve a pessoa em `already`, com o horário original.
- **Por momento.** Quem entrou na cerimônia ainda precisa ser recebido na festa.
- **Família de uma vez**, na mesma escrita, e quem veio a mais pode ser nomeado na porta enquanto houver lugar livre no convite. Lotado, recusa: aumentar o convite é decisão de quem organiza.
- **Pela lista e pela conta.** A portaria mostra os convites do momento e, no principal, as contas confirmadas que não estão na lista. Assim serve também ao rolê que não usa lista; consultar não cria linha nenhuma.

## Uma presença, dois caminhos

Quem está na lista e tem conta aparece uma vez. `participation.checkins` e `participation.arrivals` são mantidas como o mesmo fato no momento principal, na mesma transação: validar o código marca a chegada; marcar pelo nome registra o check-in; desfazer, cancelar, remover ou bloquear retira dos dois; assumir o nome na lista depois de entrar conserva a presença. Conta bloqueada aparece como `blocked` e não pode ser marcada.

## Quem pode

| | OWNER | HOST | MANAGER | DOOR | VIEWER |
| --- | --- | --- | --- | --- | --- |
| Ver a portaria | sim | sim | sim | sim | sim |
| Marcar, desfazer e validar código | sim | sim | sim | sim | não |
| Colocar alguém novo na lista | sim | sim | sim | não | não |

`check-ins/validate` deixa de ser exclusivo do criador; ampliar para DOOR é o motivo de o papel existir. `check-ins/{userId}/revoke` permanece do criador. A portaria nunca devolve telefone ou e-mail.

## Janela

Abre 3 h antes do início do momento e fecha 6 h depois do fim. Sem horário próprio, usa o do evento; sem fim, conta 12 h desde o início. Fora dela, `checkin_unavailable` (409). A folga existe porque a equipe chega antes, festa atrasa e marca errada se corrige no fim. A janela do código do participante não mudou (30 min antes até o fim): ele é uma credencial, a marca da equipe não.

Sem data não há portaria.

## Limite de escrita

Receber convidados é repetitivo: as escritas `door.*` têm 4× o limite por minuto das demais ações de participação.

## Limites conhecidos

- **Precisa de internet.** Sem conexão nada é marcado e o app avisa; repetir usa a mesma chave e não duplica. Trabalhar offline exigiria guardar a lista no aparelho e resolver conflitos entre portas; fica para quando houver evidência de uso em lugar sem sinal.
- O limite por origem do Identity (60/min por IP) é compartilhado por celulares na mesma rede. Deve ser revisto antes de produção.
- Sem leitura de QR code: o código do participante é digitado.
- Não registra saída nem quantas vezes a pessoa entrou.
- Presença não comprova identidade, pagamento ou ingresso externo.
