# VZN Base Defense — design

Status: design + plugin skeleton (not deployed). Production and the
2026-12-31 wipe are untouched by this change.

Two server-only features for player outposts, expanding mechanics that
already exist instead of inventing parallel systems:

## 1. Bounty on NPC aggressors at a player base

Today the crime/bounty system (`CrimeSystem`/`BountyBook`) only books a
bounty when a police witness of a faction with a legal system sees the
crime. A player outpost has no police, so a Shek or Holy Nation squad
that attacks the owner's characters at home carries no bounty.

Expansion: a server-only plugin observes resolved combat hits
(`ICombatHitObserver`, apiVersion 11). When an NPC attacker lands a hit
on a player-clan character inside that clan's outpost radius, the plugin
queues a bounty through the public mod API
`CrimeSystem.AssignBounty(world, attacker, faction, amount)`, so the
existing ledger, expiry, cage handover, desk claim and bounty-hunter
reactions all apply unchanged — including against big factions such as
Shek Kingdom and Holy Nation.

Anti-exploit rules (see `BaseDefenseRules`):

- The bounty is funded by the base owner's clan treasury, not minted by
  the system: provoking attacks cannot farm cats (zero-sum).
- One booking per attacker per cooldown window; daily cap per outpost.
- Amount scales with the attacker's combat stats, clamped to a floor
  (Assault-equivalent 500) and a ceiling, so late-game aggressors are
  worth capturing and weak ones are not a farm.
- No booking during declared war / official raids (raid scaling already
  prices those), and never for player attackers (PvP has its own rules).

Open integration points, to confirm in lab against 0.61 assemblies:
resolving a character's clan and outpost ownership/radius from the
observer, debiting the clan treasury, and queueing the assignment for a
serial phase (observers must not mutate world state inline).

## 2. Fixed outpost guards without temporary mercenaries

Today the only option is the vanilla temporary contract
(`Contract_DefendPlayerBase`). This feature replaces the temporary
contract with a standing guard detachment per outpost:

- Guard count by outpost tier (2/4/6/8), modest equipment, slow respawn.
- Paid as daily upkeep from the clan treasury — not free. Free permanent
  guards would break raids/PvP and remove an economy drain; upkeep keeps
  the drain and scales with base size.
- Guards hold posts (gate/turret), do not attack allies/visitors, and
  freeze with the clan offline like other clan members.
- If upkeep cannot be paid, guards desert (despawn) instead of going
  into debt.

Open integration points: spawning NPC squads loyal to a clan from a
server-only plugin, post/turret AI assignment, persistence of the
detachment across saves (`IModSaveData`), and interaction with
`noOfflineRaids`/`freezeOffline`.

## Rollout

1. Lab only: build against the current release assemblies, run in an
   isolated container with bots, verify bounty booking and guard upkeep.
2. Feature 1 first (smaller surface), measure one week.
3. Feature 2 only with the upkeep design approved and guard caps tuned
   from lab raid tests.
4. Nothing ships to production without explicit approval; clients never
   install anything (`serverOnly: true`).
