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
- patches/: correcoes especificas do projeto.
- docs/: documentacao tecnica.

## Arquitetura Git

- origin/main: desenvolvimento principal VZN.
- upstream/master: codigo oficial do Meitou.
- fix/*: correcoes isoladas.
- infra/*: melhorias de infraestrutura.

## Seguranca

Credenciais, arquivos de ambiente, saves, backups e dados
privados dos jogadores nao devem ser versionados.

## Estado da infraestrutura

Esta estrutura representa uma copia dos scripts operacionais
existentes. A integracao automatica entre o fork e o ambiente
de producao ainda necessita de validacao.

O atualizador operacional ainda acompanha as releases oficiais.
Nenhum script deve ser implantado sem homologacao previa.
