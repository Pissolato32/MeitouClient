# VZN Base Defense — design

Status: bounty integration implemented and lab-tested against 0.63.0
(isolated container, bots; production untouched). Standing guards are
still design only. Nothing ships to production without explicit approval;
clients never install anything (`serverOnly: true`, apiVersion 11).

Two server-only features for player outposts, expanding mechanics that
already exist instead of inventing parallel systems:

## 1. Bounty on NPC aggressors at a player base

Today the crime/bounty system (`CrimeSystem`/`BountyBook`) only books a
bounty when a police witness of a faction with a legal system sees the
crime. A player outpost has no police, so a Shek or Holy Nation squad
that attacks the owner's characters at home carries no bounty.

Implementation (`infra-vzn/plugins/VznBaseDefense/`): the plugin's
`ICombatHitObserver` only queues resolved hits; its `SlowWorld` (serial
phase) resolves attacker/victim, checks the victim is a player-clan
character inside that clan's own outpost radius (`World.Buildings.Towns`,
owner + radius, twins excluded), applies `BaseDefenseRules`, debits the
base owner's clan treasury and books through the public API
`CrimeSystem.AssignBounty(world, attacker, faction, amount)`, so the
existing ledger, expiry, cage handover, desk claim and bounty-hunter
reactions all apply unchanged.

Booking faction: a player clan has no booking faction of its own
(clans are dynamic indices past the base faction table, so
`CrimeFactions.BookingOf` refuses them and `AssignBounty` returns -1),
so the bounty is booked under a neutral NPC faction that books
bounties, never under the attacker faction's own booking faction (its
guards would not hunt their own). The native payout to a claimant is
offset by the owner's treasury debit, so no cats are minted net
(zero-sum). Note entries at or above 10,000 cats never expire, and
bookings accumulate onto the same ledger entry, renewing its expiry.

Anti-exploit rules (see `BaseDefenseRules`, mirror-tested in
`infra-vzn/tests/test_base_defense_rules.py`):

- The bounty is funded by the base owner's clan treasury, not minted by
  the system: provoking attacks cannot farm cats (zero-sum).
- One booking per attacker per cooldown window (~30 game-minutes);
  daily cap per outpost (50,000 cats per game day).
- Amount scales with the attacker's combat stat sum (40 cats/point),
  clamped to a floor (Assault-equivalent 500) and a ceiling (25,000).
- No booking during declared war (`WarRegistry.FindBetween`), and never
  for player attackers (PvP has its own rules). Official-raid exclusion
  is not yet wired: raid campaigns are not exposed to the plugin through
  a public query, so a raid aggressor can currently be booked like any
  other NPC aggressor (bounded by cooldown + daily cap + owner funding).
- Cooldown/daily state persists via `IModSaveData` and is hashed via
  `IStateHashed`. Note attacker identity is slot+generation, which
  changes across save loads, so cooldowns reset on reload (daily cap,
  keyed by outpost number and game day, survives).

Build (reproducible): extract `Meitou.Core.dll`, `Meitou.Data.dll`,
`Meitou.Simulation.dll`, `MeitouClient.dll` from the exact server image
under test into a `refs/` folder, then
`dotnet build -c Release -p:MeitouRefs=/path/to/refs` in
`infra-vzn/plugins/VznBaseDefense/` (see the csproj). Install by copying
`VznBaseDefense.dll` + `meitou.json` to
`<data>/plugins/VznBaseDefense/` on the server.

Lab validation (0.63.0, isolated internal network, 2 bots, world new):
plugin loads as `[serverOnly]`; a bot outpost was built, funded, and
attacked by spawned hostile NPCs inside its radius; bounties were booked
(3,880 / 3,600 / 1,120 cats) with matching owner-treasury debits and
`CrimeEventKind.Booked` observer events. Expiry follows the native rule
(0.04 game-hours per cat, permanent from 10,000) and payment the native
desk/cage flow (`IBountyPaymentObserver` is wired for observability);
both are engine mechanics, not plugin code.

## 2. Fixed outpost guards without temporary mercenaries

Design only, not implemented. Today the only option is the vanilla
temporary contract (`Contract_DefendPlayerBase`). This feature replaces
the temporary contract with a standing guard detachment per outpost:

- Guard count by outpost tier (2/4/6/8), modest equipment, slow respawn.
- Paid as daily upkeep from the clan treasury (250 cats/guard/day) —
  not free. Free permanent guards would break raids/PvP and remove an
  economy drain; upkeep keeps the drain and scales with base size.
- Guards hold posts (gate/turret), do not attack allies/visitors, and
  freeze with the clan offline like other clan members.
- If upkeep cannot be paid, guards desert (despawn) instead of going
  into debt.

Open integration points: spawning NPC squads loyal to a clan from a
server-only plugin, post/turret AI assignment, persistence of the
detachment across saves (`IModSaveData`), and interaction with
`noOfflineRaids`/`freezeOffline`.

## Rollout

1. Lab only: done for feature 1 against 0.63.0 (above).
2. Feature 1 first (smaller surface), measure one week — only with
   explicit approval to deploy to production.
3. Feature 2 only with the upkeep design approved and guard caps tuned
   from lab raid tests.
4. Nothing ships to production without explicit approval; clients never
   install anything (`serverOnly: true`).
