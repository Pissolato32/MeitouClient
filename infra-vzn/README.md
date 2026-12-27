# VZN Brasil - Meitou ARM64 Infrastructure

Infraestrutura DevOps do servidor multiplayer VZN Brasil,
executado em Linux ARM64 na Oracle Cloud.

## Recursos

- Compilacao nativa ARM64.
- Atualizacao automatica de versoes.
- Homologacao isolada com bots.
- Validacao de backups e bancos SQLite.
- Rollback de atualizacoes.
- Politica de retencao.
- Monitoramento de CPU, RAM, disco, rede e world tick.
- Notificacoes e anuncios via Discord.
- Configuracoes de desempenho.

## Diretorios

- scripts/: scripts operacionais Bash e Python.
- systemd/: servicos e agendamentos.

## Arquitetura Git

- origin/main: unico branch ativo do fork VZN.
- upstream/master: codigo oficial do Meitou.

O timer operacional acompanha as releases estaveis oficiais; publicar no
fork nao implanta os scripts no servidor. Antes de implantar um script,
comparar a versao do repositorio com a instalada e homologar a mudanca.

## Seguranca

Credenciais, arquivos de ambiente, saves, backups e dados
privados dos jogadores nao devem ser versionados.

## Estado da infraestrutura

Os scripts versionados e os scripts instalados no lab podem divergir.
A reconciliacao esta acompanhada na issue #2 do fork. A integracao
automatica entre o fork e o ambiente de producao ainda necessita de
validacao.

O atualizador operacional ainda acompanha as releases oficiais.
Nenhum script deve ser implantado sem homologacao previa.
