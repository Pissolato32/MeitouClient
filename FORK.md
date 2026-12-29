# Fork VZN Brasil — política e registro

Este fork existe para operar o servidor multiplayer **VZN Brasil** em Linux
ARM64 (Oracle Cloud). O desenvolvimento do jogo é do upstream
[VlcekM/MeitouClient](https://github.com/VlcekM/MeitouClient); este documento
registra o que é só do fork, como sincronizamos e o que já foi absorvido.

## Regras do fork

1. **Diff mínimo.** Correções de gameplay são propostas primeiro ao upstream.
   Só ficam no fork enquanto não são aceitas, e cada uma entra na tabela abaixo.
2. **Infra isolada.** O que é operação do servidor vive em `infra-vzn/` e não
   deve vazar para `src/`, `launcher/` ou `site/`.
3. **Sem custos sem aprovação.** Não ativar serviços pagos do GitHub (ou de
   terceiros) neste fork sem aprovação explícita do mantenedor. Este
   repositório é público: Actions em runners padrão, Dependabot, secret
   scanning e push protection são gratuitos para repositórios públicos.
   Workflows herdados que publicam releases/imagens ficam inertes ou
   desativados aqui (ver "Workflows herdados").
4. **Segredos fora do Git.** Credenciais, `.env`, saves, backups e dados de
   jogadores nunca são versionados (ver `infra-vzn/.gitignore`). Ao receber um
   alerta de segredo (GitHub/GitGuardian): confirmar se é válido, **rotacionar
   primeiro**, depois limpar o histórico se necessário. Apagar do HEAD não
   invalida um segredo já publicado.
5. **Publicar no fork não implanta.** O servidor acompanha releases oficiais;
   scripts versionados só vão ao lab após revisão, dry-run e homologação
   (ver `infra-vzn/README.md`).

## Sincronização com o upstream

O upstream anda muito rápido (várias releases por semana). O workflow
`fork-sync.yml` roda semanalmente (e sob demanda), tenta o merge de
`upstream/master` numa branch `sync/upstream-<data>` e abre um PR para `main`
quando o merge é limpo; se houver conflito, abre uma issue listando os
arquivos conflitantes em vez de forçar qualquer coisa.

Observação: PRs criados com o `GITHUB_TOKEN` não disparam outros workflows
automaticamente (limitação do GitHub). Antes de mergear um PR de sync, feche
e reabra o PR ou empurre um commit vazio para rodar o CI, e rode a suíte
rápida localmente.

Checklist de cada sync:

- [ ] CI verde (testes rápidos + replay) e `fork-ci` verde.
- [ ] Tabela de patches abaixo revisada: remover o que o upstream absorveu.
- [ ] `infra-vzn/README.md` atualizado se scripts/estado do lab mudarem.
- [ ] Homologação isolada antes de qualquer implantação no servidor.

## Registro de patches do fork

| Patch / tema | Estado | Observação |
|---|---|---|
| Boss respawn / boss town recovery | Integrado no port VZN | Commits "Record boss … included in VZN port" (2026-12-27) |
| Town faction restore | Integrado no port VZN | Idem |
| Robot repair | Integrado no port VZN | Idem |
| Animation lengths | Integrado upstream | Não manter diff local |
| Dusk lighting | Integrado upstream | Não manter diff local |
| Particle stepping | Integrado upstream | Não manter diff local |
| IK | Substituído pelo solver upstream | Não reintroduzir |
| Visual clock / GI | Integrado upstream | Não manter diff local |
| Cache de release oficial + RCON | Mergeado no fork | Reavaliar a cada sync |
| Updater ARM64 + scripts do lab | Só do fork (`infra-vzn/`) | Objetivo de longo prazo: imagem multi-arch upstream, ver `docs/fork-arm64-multiarch-proposal.md` |
| Proposta de apostas no sparring | Branch `codex/staked-sparring-proposal` | Abrir issue/PR upstream antes que divirja; não mergear no fork sem decisão |

## Workflows herdados

Herdados do upstream e que **não** devem publicar nada a partir deste fork:
`nightly.yml` (guard de repositório no job principal), `release.yml`,
`launcher-release.yml`, `site-image.yml`, `services-image.yml`,
`server-image.yml` (imagem hardcoded `ghcr.io/vlcekm/meitou-server`, só
`linux/amd64`). Na aba Actions do fork, mantenha desativados os que não usa.
Workflows do fork: `tests.yml` (adaptado para `main`), `fork-ci.yml`,
`fork-arm64.yml`, `fork-sync.yml` — todos em runners padrão de repositório
público, sem custo.

## Qualidade de código (incremental, sem big bang)

O código do jogo é majoritariamente upstream; melhorias estruturais devem ser
propostas lá, em passos pequenos e medidos:

- Arquivos muito grandes (ex.: `AiSystem.cs`, renderers de foliage/water)
  só refatorar junto de uma mudança funcional, com testes de replay verdes.
- Reduzir `Console.WriteLine` e `catch (Exception)` genéricos nos hot paths,
  preferindo logging estruturado e exceções específicas; analyzers novos
  entram como sugestão antes de virar erro.
- `async void` só em handlers de UI; `.Result`/`.Wait()` fora de caminhos de
  simulação/rede.
- Dependências: Dependabot semanal (NuGet, Actions, Docker) com PRs
  agrupados; acompanhar prereleases (Harmony, MoonSharp) antes de subir.

## Segurança — checklist pendente do mantenedor

- [ ] Revisar os alertas de segredo de dez/2026 (GitGuardian) e rotacionar o
      que for válido.
- [ ] Confirmar em Settings → Code security: secret scanning e push
      protection ligados (gratuitos em repo público).
- [ ] Confirmar Dependabot alerts ligados (gratuitos).
- [ ] Não ligar Code Security/Secret Protection pagos, runners maiores ou
      qualquer add-on sem aprovação explícita.
