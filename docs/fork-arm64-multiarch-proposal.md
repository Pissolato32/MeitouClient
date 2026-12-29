# Proposal (draft for upstream): multi-arch dedicated-server image

Status: draft prepared in the VZN fork. **Not opened upstream yet** — the fork
maintainer reviews and approves the text before anything is posted.

## Draft issue text (English)

Title: `Dedicated server: publish a linux/arm64 image alongside linux/amd64`

> We run a public Meitou dedicated server (VZN Brasil) on an ARM64 Linux host
> (Oracle Cloud). Today `server-image.yml` publishes only `linux/amd64` from
> the `linux-x64` release zip, so ARM64 operators have to compile natively and
> maintain their own updater/rollback tooling around each release.
>
> Proposal, in small steps:
>
> 1. Build/publish a `linux-arm64` server package in the release workflow
>    (same headless `--server --no-gpu` payload, `linux-arm64` RID).
> 2. Extend `server-image.yml` to a buildx matrix (`linux/amd64`,
>    `linux/arm64`) pushing one multi-arch manifest to GHCR under the existing
>    tags. The Dockerfile already only copies the package and installs
>    `libicu74`/`ca-certificates`, both available for arm64 on Ubuntu 24.04.
> 3. Keep the amd64 path byte-for-byte behaviourally identical; arm64 is
>    additive.
>
> Happy to test on real ARM64 hardware (boot, save load, RCON, bots/homologation)
> and to send the workflow PR. Public-repo Actions/GHCR usage stays within the
> free tier for public repositories/packages.

## Why this matters for the fork

- Removes the need to compile natively on the lab host for every release.
- Shrinks `infra-vzn/scripts/update-meitou-arm64.sh` to backup/homologation/
  rollback around an official image.
- Other ARM64 operators (Raspberry Pi 5, Oracle Ampere, Graviton) get the same
  path instead of each maintaining a fork.

## Risks / open questions for upstream

- Native dependencies in the linux-arm64 publish (Silk.NET, shaderc, SPIRV-Cross,
  OpenAL) — the headless server may not need all of them; needs a boot test.
- Release asset naming and launcher behaviour must not change for x64 users.
- CI time: one extra matrix leg on the standard ARM64 runner.
