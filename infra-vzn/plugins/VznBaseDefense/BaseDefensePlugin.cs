using Meitou.Modding;
using Meitou.Simulation;
using Meitou.Simulation.Combat;
using Meitou.Simulation.Crime;

namespace VznBaseDefense;

/// <summary>
/// Server-only plugin expanding two existing mechanics to player outposts:
/// bounty booking for NPC aggressors at a player base, and standing
/// outpost guards paid by daily upkeep instead of temporary mercenary
/// contracts. Design: docs/base-defense-plugin.md.
///
/// STATUS: skeleton. The pure rules in <see cref="BaseDefenseRules"/> are
/// final and tested; the world-integration points marked TODO must be
/// confirmed against the current release assemblies in an isolated lab
/// before this is built or deployed anywhere. Nothing here runs in
/// production.
/// </summary>
public sealed class BaseDefensePlugin : IMod
{
    public void Initialize(ModContext context) =>
        context.AddSystem("vzn-base-defense", _ => new BaseDefenseSystem(), SystemAnchor.End);
}

sealed class BaseDefenseSystem : ICombatHitObserver
{
    // Per-attacker last booking tick and per-outpost daily totals.
    // TODO(lab): persist via IModSaveData and hash via IStateHashed.
    readonly Dictionary<CharacterId, long> _lastBooking = new();

    public void HitResolved(World world, in CombatHit hit)
    {
        if (!hit.Intended || !hit.VictimWasAlive) return;
        if (hit.Source == CombatHitSource.Execution) return;

        // TODO(lab): resolve attacker/victim factions and clans, whether
        // the attacker is NPC, whether the victim belongs to a player
        // clan, and whether VictimPosition is inside that clan's outpost.
        // TODO(lab): declared-war / official-raid check.
        // TODO(lab): attacker combat stat sum, owner treasury, daily total.
        //
        // Once resolved, the decision is BaseDefenseRules.ShouldBookBounty
        // and the booking itself must be queued for a serial phase
        // (observers must not mutate world state inline):
        //
        //   int amount = BaseDefenseRules.BountyAmount(attackerStatSum);
        //   CrimeSystem.AssignBounty(world, hit.Attacker, victimFaction, amount);
        //
        // AssignBounty books under the faction's legal system, so the
        // existing ledger/expiry/cage-handover/desk-claim flow applies
        // unchanged, including for Shek/Holy Nation aggressors. The
        // amount is debited from the base owner's treasury (zero-sum).
        _ = _lastBooking;
    }
}
