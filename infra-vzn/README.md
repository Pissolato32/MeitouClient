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
fork nao implanta os scripts no servidor. Os scripts de atualizacao e
dimensionamento versionados correspondem aos instalados no lab em
2026-12-27; a dependencia `meitou_config_migration.py` tambem esta
versionada. Compare os hashes antes de qualquer sincronizacao.

## Seguranca

Credenciais, arquivos de ambiente, saves, backups e dados
privados dos jogadores nao devem ser versionados.

## Estado da infraestrutura

## Verificacao e atualizacao

O servico `meitou-update.timer` roda como `ubuntu`, com diretorio de
trabalho `/mnt/dados/meitou-arm64` e ambiente em
`/etc/meitou-monitor.env`. O disco `/mnt/dados` precisa estar montado;
Docker, Git e Python 3 precisam estar disponiveis. O atualizador exige
espaco e memoria suficientes e adia a operacao quando os limites nao sao
atendidos.

Antes de alterar scripts no lab, revise o diff e valide a sintaxe Bash e
Python. Consulte a release sem atualizar com:

```sh
./check-meitou-update.sh --check
```

Valide os parametros para uma versao fixada sem alterar containers ou
volumes:

```sh
./update-meitou-arm64.sh 0.53.0 --dry-run --build-cpus 2 --build-memory 5g \
  --lab-memory 5632m --bots-memory 512m --host-reserve 1.5 \
  --min-runtime 2 --timeout 1800 --timeout-global 3600 --retention-rollbacks 3
```

Uma atualizacao real passa por backup e predeploy, que executa homologacao
isolada antes de trocar o container. A saida do atualizador informa o nome
do container de rollback, o volume original e os comandos de recuperacao.
O rollback manual perde o progresso gravado depois da atualizacao; preserve
e confira o backup antes de prosseguir. O timer continua acompanhando
somente releases oficiais; publicar no fork nao implanta scripts nem
implanta um build do fork.

Em 2026-12-27, `check-meitou-update.sh --check` e `update-meitou-arm64.sh
0.53.0 --dry-run` passaram no lab. A homologacao de release nao foi
reexecutada, pois nao havia release nova para implantar. O timer ficou
ativo e o container oficial permaneceu em execucao.

O atualizador operacional acompanha as releases oficiais. Nenhum script
deve ser implantado sem revisao e homologacao previa.
