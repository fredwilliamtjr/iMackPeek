# Validação local de favoritos no Safari — 03/12/2026

Resultado: o mecanismo experimental de leitura e gravação local foi validado
no Safari deste Mac. A funcionalidade de sincronização ainda não foi integrada
ao aplicativo.

## Ambiente e escopo

- MacBook Pro, Apple M5 Max; macOS 27.2.1; Safari 27.2.
- Worktree `codex/feature/validacao-safari`, a partir de `origin/main` (`ad327ca`).
- Chrome foi apenas lido. Nenhum perfil, conta, extensão ou configuração de
  sincronização de navegador foi alterado.
- O Safari apresentou 12 favoritos padrão e 2 itens da Lista de Leitura no
  início. Os testes ficaram numa pasta própria, removida ao final.
- O aplicativo instalado iMackPeek 0.3.1 não foi substituído nem modificado.

## Método testado

O script `scripts/validation/safari_bookmarks_probe.py` lê `Bookmarks.plist`,
preserva a árvore existente e altera somente uma pasta temporária identificada
por UUID. A gravação usa arquivo temporário e substituição atômica, com
comparação do conteúdo antes da substituição para detectar alterações
concorrentes durante a preparação. Isso reduz a janela de disputa, mas não é
um bloqueio compartilhado com Safari/iCloud nem elimina toda possibilidade de
corrida. Não foram usados AppleScript, cliques para criar os itens ou uma API
pública de favoritos do Safari. A interface nativa foi usada para observar os
resultados, editar um título e encerrar/reabrir normalmente o Safari.

O snapshot inicial e os hashes dos arquivos de origem do Chrome ficaram em
uma pasta temporária privada, fora do repositório. URLs e títulos reais não
foram incluídos neste relatório.

## Evidências

| Teste | Resultado observado |
|---|---|
| Criar pasta, subpasta e dois favoritos por código com Safari aberto | Apareceram automaticamente no editor do Safari, sem reiniciar |
| Alterar título e URL, mover favorito para subpasta por código | Alterações visíveis no editor, mantendo UUID do favorito |
| Alterar o título no próprio Safari | Nova alteração lida pelo script no arquivo local |
| Fechar e reabrir normalmente | Títulos, URL e estrutura permaneceram |
| Excluir um favorito por código | Busca do Safari passou de 2 para 1 resultado |
| Copiar cinco favoritos reais de `Chrome/Default/AccountBookmarks` | Pasta no Safari mostrou cinco itens |
| Comparar amostra real com a origem | Cinco pares título/URL correspondentes, sem duplicados |
| Fechar e reabrir após copiar a amostra real | Pasta continuou com cinco itens |
| Inspecionar metadados da amostra | Os cinco itens receberam metadados `Sync` pelo ecossistema do Safari |
| Integridade do Chrome | SHA-256 de `AccountBookmarks` permaneceu igual ao registrado antes da cópia |
| Remover somente a pasta temporária e reabrir o Safari | Pasta não reapareceu; ficaram os 12 favoritos padrão e os 2 itens da Lista de Leitura |
| Comparar conteúdo externo à pasta temporária | Conteúdo, UUIDs dos favoritos/pastas existentes e ordem preservados |

Durante o teste, Safari atualizou metadados de prévias e regenerou os UUIDs
da raiz e do item de histórico. A proteção inicial interrompeu a próxima
gravação ao detectar isso. Após identificar essas diferenças, a comparação
foi ajustada para ignorar somente esses metadados automáticos, mantendo a
verificação do conteúdo dos favoritos e da estrutura. Os dados atuais do
Safari foram preservados; o snapshot inicial não foi restaurado por cima deles.

## Limites e consequência para a implementação

- Validado: Chrome → armazenamento local do Safari → interface do Safari,
  incluindo atualização com navegador aberto e persistência após reinícios.
- Não validado: chegada em iPhone/outro Mac, sincronização prolongada sob
  concorrência, recuperação de conflitos em escala ou comportamento em outras
  versões do Safari/macOS. Metadados `Sync` não provam chegada a outro aparelho.
- O método usa formato interno do Safari. Não deve ser apresentado como API
  pública estável nem como sincronizador pronto para uso contínuo.
- Para o aplicativo final: preservar IDs e metadados, controlar concorrência,
  tratar exclusões e falhas por destino, guardar backups e verificar permissões
  na identidade do próprio app. A prova foi executada pelo processo de teste,
  não pelo binário distribuído do iMackPeek.
- A primeira direção a implementar deve ser Chrome → Safari, conforme a
  prioridade informada por Fred. Os modos iniciais juntar/escolher origem
  continuam sendo requisitos para a funcionalidade final.
