namespace VznBaseDefense;

/// <summary>
/// Pure decision rules for the base-defense plugin. No game types here:
/// the observer/system layer feeds plain values in, so these rules are
/// unit-testable without the engine assemblies.
/// </summary>
public static class BaseDefenseRules
{
    public const int BountyFloor = 500;        // vanilla Assault equivalent
    public const int BountyCeiling = 25_000;   // below Treason (50_000)
    public const int BountyPerStatPoint = 40;  // cats per point of attacker combat stat sum
    public const int DailyBountyCapPerOutpost = 50_000;
    public const long AttackerCooldownTicks = 60L * 60 * 30; // ~30 game-minutes at 30 tps

    /// <summary>Bounty for an NPC aggressor, scaled by strength and clamped.</summary>
    public static int BountyAmount(int attackerCombatStatSum)
    {
        if (attackerCombatStatSum <= 0) return BountyFloor;
        long scaled = (long)attackerCombatStatSum * BountyPerStatPoint;
        if (scaled < BountyFloor) return BountyFloor;
        if (scaled > BountyCeiling) return BountyCeiling;
        return (int)scaled;
    }

    /// <summary>
    /// Whether a hit should book a bounty. Zero-sum funding and the caps
    /// are the anti-farm core: the base owner pays, so provoking attacks
    /// can never mint cats.
    /// </summary>
    public static bool ShouldBookBounty(
        bool attackerIsNpc,
        bool victimIsPlayerClan,
        bool insideVictimOutpost,
        bool declaredWarOrOfficialRaid,
        long ticksSinceLastBookingForAttacker,
        int bookedTodayAtOutpost,
        int amount,
        int ownerTreasury)
    {
        if (!attackerIsNpc || !victimIsPlayerClan || !insideVictimOutpost) return false;
        if (declaredWarOrOfficialRaid) return false;
        if (ticksSinceLastBookingForAttacker < AttackerCooldownTicks) return false;
        if (bookedTodayAtOutpost + amount > DailyBountyCapPerOutpost) return false;
        if (ownerTreasury < amount) return false;
        return true;
    }

    /// <summary>Standing guards allowed per outpost tier (0..3).</summary>
    public static int GuardsForTier(int tier) => tier switch
    {
        <= 0 => 2,
        1 => 4,
        2 => 6,
        _ => 8,
    };

    public const int GuardDailyUpkeep = 250; // cats per guard per day

    /// <summary>Daily upkeep for a detachment; guards desert if unpaid.</summary>
    public static int DailyUpkeep(int guardCount) =>
        guardCount <= 0 ? 0 : guardCount * GuardDailyUpkeep;

    public static bool CanAffordUpkeep(int guardCount, int clanTreasury) =>
        clanTreasury >= DailyUpkeep(guardCount);
}
