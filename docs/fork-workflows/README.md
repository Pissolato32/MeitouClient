# Workflows do fork (prontos para ativar, sem custo)

Estes arquivos estão aqui porque o GitHub App usado para abrir o PR não tem a
permissão **Workflows** neste repositório, então ele não consegue criar ou
alterar arquivos em `.github/workflows/` (erro 403 da API). Nada aqui é pago:
o repositório é público e os workflows usam apenas runners padrão, gratuitos
para repositórios públicos. **Não ative serviços pagos** para usar isto.

## Como ativar (2 minutos, pelo mantenedor)

1. Não há um botão para o dono da conta adicionar a permissão Workflows a um
   GitHub App: as permissões são definidas pelo dono do app (Meta/Muse) e o
   usuário só aprova quando o app passa a pedi-las. Confira em
   GitHub → Settings → Applications → Installed GitHub Apps → Muse →
   Configure: se "Workflows" não aparece nem há atualização pendente, mova os
   arquivos manualmente pela interface web/local com a sua própria conta.
2. Mova:
   - `fork-ci.yml` → `.github/workflows/fork-ci.yml`
   - `fork-arm64.yml` → `.github/workflows/fork-arm64.yml`
   - `fork-sync.yml` → `.github/workflows/fork-sync.yml`
   - Aplique o guard de `nightly.yml.with-fork-guard` em
     `.github/workflows/nightly.yml` (job `version` só roda no upstream).
3. Na aba Actions, desative os workflows herdados que o fork não usa
   (release, launcher-release, site-image, services-image), conforme
   `FORK.md`.
4. Rode `Fork CI` e `Fork ARM64 build` manualmente uma vez para validar.

## O que cada um faz

- `fork-ci.yml`: shellcheck, ruff (só erros óbvios), testes unitários da
  infra e gitleaks na árvore de trabalho, quando `infra-vzn/` muda.
- `fork-arm64.yml`: build + testes rápidos nativos em `ubuntu-24.04-arm`,
  semanal e manual. Não publica nada.
- `fork-sync.yml`: tenta merge semanal de `upstream/master`; merge limpo vira
  PR, conflito vira issue com os arquivos. PR criado com `GITHUB_TOKEN` não
  dispara CI automaticamente — feche/reabra antes de mergear.
