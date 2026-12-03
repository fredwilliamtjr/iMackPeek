# Favoritos locais — plano de implementação

Objetivo: sincronizar favoritos e pastas entre os perfis selecionados de
Safari, Chrome, Canary e Firefox, raiz com raiz, sem pasta intermediária.

Desenho aprovado: nova aba Favoritos; juntar ou escolher origem na primeira
sincronização; motor local com identidades e snapshots por perfil; backups,
prévia inicial e retomada de falhas por navegador. Safari aceita gravações com
o navegador aberto na versão validada. Os outros adaptadores de arquivo
aguardam o navegador fechar para aplicar, sem alterar controles de segurança.

- [ ] Tipos comuns, testes do motor, união inicial e origem inicial.
- [ ] Reconciliação de inclusão, edição, movimento, ordem e exclusão; idempotência e conflitos.
- [ ] Descoberta de perfis e adaptadores Safari/Chromium/Firefox com testes em arquivos descartáveis.
- [ ] Persistência e coordenador; execução contínua independente da janela; resultados parciais.
- [ ] Aba Favoritos com seleção de perfis, prévia, iniciar/pausar e estado por navegador.
- [ ] Testes completos, build universal, validação do app em ambiente isolado e Safari real autorizado.
- [ ] Commit/push, merge na branch principal real (`main`), instalação local e verificação da versão instalada.

Nenhuma configuração ou favorito do Chrome real será modificado para testar.
O recurso inicia desativado e só altera os perfis após aplicar a prévia.
