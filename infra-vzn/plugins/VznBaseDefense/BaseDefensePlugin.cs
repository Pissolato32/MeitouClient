using System.Numerics;
using Meitou.Data.Gameplay.Bodies;
using Meitou.Modding;
using Meitou.Simulation;
using Meitou.Simulation.Combat;
using Meitou.Simulation.Crime;

namespace VznBaseDefense;

/// <summary>
/// Server-only plugin expanding existing mechanics to player outposts:
/// bounty booking for NPC aggressors at a player base, and (design only,
/// not implemented here) standing outpost guards paid by daily upkeep.
/// Design: docs/base-defense-plugin.md.
///
/// Bounty flow: ICombatHitObserver only queues the hit; SlowWorld (serial)
/// resolves attacker/victim/outpost, applies BaseDefenseRules, debits the
/// base owner's clan treasury (zero-sum sink) and books through the public
/// CrimeSystem.AssignBounty API so ledger/expiry/cage/desk flow applies
/// unchanged. A player clan has no booking faction of its own, so the
/// bounty is booked under a neutral NPC faction that books bounties,
/// never under the attacker faction's own booking faction (its guards
/// would not hunt their own); the native payout to a claimant is then
/// offset by the owner's debit, so no cats are minted net.
/// </summary>
public sealed class BaseDefensePlugin : IMod
{
    public void Initialize(ModContext context) =>
        context.AddSystem("vzn-base-defense", _ => new BaseDefenseSystem(), SystemAnchor.End);
}

sealed class BaseDefenseSystem : ICombatHitObserver, ICrimeObserver, IBountyPaymentObserver, IModSaveData, IStateHashed
{
    readonly Queue<CombatHit> _pending = new();
    // Attacker identity (slot+generation at booking time) -> last booking tick.
    readonly Dictionary<CharacterId, long> _lastBooking = new();
    // Outpost number -> (game day, booked total that day).
    readonly Dictionary<int, (long Day, int Total)> _daily = new();
    int _fallbackBookingFaction = -2; // -2 unresolved, -1 none found

    public void HitResolved(World world, in CombatHit hit)
    {
        if (!hit.Intended || !hit.VictimWasAlive) return;
        if (hit.Source == CombatHitSource.Execution) return;
        _pending.Enqueue(hit);
    }

    public void SlowWorld(World world)
    {
        // A throwing hook is disabled for the rest of the world; never let
        // one bad hit kill the observer.
        while (_pending.Count > 0)
        {
            try { Process(world, _pending.Dequeue()); }
            catch (Exception e) { Console.WriteLine($"vzn-base-defense: process failed: {e.GetType().Name}: {e.Message}"); }
        }
    }

    void Process(World world, in CombatHit hit)
    {
        var table = world.Characters;
        if (!table.TryResolveNext(hit.Attacker, out int aSlot)) return;
        if (!table.TryResolveNext(hit.Victim, out int vSlot)) return;
        if (table.Cold(aSlot) is not { } attacker) return;
        if (table.Cold(vSlot) is not { } victim) return;

        bool attackerIsNpc = !attacker.IsPlayer && world.Players.Of(attacker.Faction) is null;
        var owner = world.Players.Of(victim.Faction);
        bool victimIsPlayerClan = victim.IsPlayer && owner is not null;
        if (!attackerIsNpc || !victimIsPlayerClan || owner is null) return;
        if (attacker.Faction == victim.Faction) return;

        // Inside the victim clan's own outpost radius?
        int outpostNumber = 0;
        foreach (var town in world.Buildings.Towns)
        {
            if (town.Owner != victim.Faction || town.Twin) continue;
            float dx = hit.VictimPosition.X - town.Position.X;
            float dz = hit.VictimPosition.Z - town.Position.Z;
            if (dx * dx + dz * dz <= town.Radius * town.Radius)
            {
                outpostNumber = town.Number;
                break;
            }
        }
        if (outpostNumber == 0) return;

        bool declaredWar = world.Players.Wars.FindBetween(attacker.Faction, victim.Faction) is not null;

        int statSum = CombatStatSum(attacker);
        int amount = BaseDefenseRules.BountyAmount(statSum);
        long day = (long)Math.Floor(world.GameHours / 24.0);
        int bookedToday = _daily.TryGetValue(outpostNumber, out var d) && d.Day == day ? d.Total : 0;
        long since = _lastBooking.TryGetValue(hit.Attacker, out long last)
            ? world.Tick - last
            : long.MaxValue;
        int treasury = owner.Money > int.MaxValue ? int.MaxValue : (int)Math.Max(0, owner.Money);

        if (!BaseDefenseRules.ShouldBookBounty(
                attackerIsNpc, victimIsPlayerClan, insideVictimOutpost: true,
                declaredWar, since, bookedToday, amount, treasury))
            return;

        var crime = world.SystemOf<CrimeSystem>();
        if (crime is null) return;

        int bookingFaction = BookingFaction(crime, attacker.Faction);
        if (bookingFaction < 0)
        {
            Console.WriteLine($"vzn-base-defense: no booking faction for attacker faction {attacker.Faction}; bounty skipped");
            return;
        }

        int booked = crime.AssignBounty(world, hit.Attacker, bookingFaction, amount);
        if (booked < 0)
        {
            Console.WriteLine($"vzn-base-defense: AssignBounty returned -1 attacker={hit.Attacker} faction={bookingFaction} amount={amount}");
            return;
        }

        // Zero-sum: owner treasury funds the bounty (sink offsetting the
        // native payout a claimant later receives from the booking faction).
        owner.Money -= amount;
        _lastBooking[hit.Attacker] = world.Tick;
        _daily[outpostNumber] = (day, bookedToday + amount);
        Console.WriteLine(
            $"vzn-base-defense: bounty booked attacker={attacker.Name}({hit.Attacker}) faction={attacker.Faction} " +
            $"bookingFaction={bookingFaction}({crime.Factions.NameOf(bookingFaction)}) amount={amount} ledgerTotal={booked} outpost={outpostNumber} " +
            $"ownerFaction={victim.Faction} ownerMoneyAfter={owner.Money}");
    }

    int BookingFaction(CrimeSystem crime, int attackerFaction)
    {
        // Neutral NPC booking faction: first faction that books bounties
        // whose booking key differs from the attacker faction's own (never
        // book Shek under Shek; its guards would not hunt their own).
        int attackerKey = crime.Factions.BookingOf(attackerFaction);
        if (_fallbackBookingFaction >= 0 &&
            crime.Factions.BookingOf(_fallbackBookingFaction) != attackerKey)
            return _fallbackBookingFaction;
        for (int f = 0; f < crime.Relations.Count; f++)
        {
            if (crime.Factions.Books(f) && crime.Factions.BookingOf(f) != attackerKey)
            {
                _fallbackBookingFaction = f;
                return f;
            }
        }
        return -1;
    }

    static int CombatStatSum(CharacterCold c)
    {
        if (c.Stats is not { } s) return 0;
        float sum = s[StatsEnumerated.MeleeAttack] + s[StatsEnumerated.MeleeDefence]
            + s[StatsEnumerated.Dexterity] + s[StatsEnumerated.Toughness]
            + s[StatsEnumerated.Strength] + s[StatsEnumerated.MartialArts]
            + s[StatsEnumerated.Crossbows];
        return (int)Math.Round(sum);
    }

    public void CrimeNoted(World world, in CrimeEvent crime)
    {
        if (crime.Kind is CrimeEventKind.Booked or CrimeEventKind.Expired or CrimeEventKind.Cleared)
            Console.WriteLine(
                $"vzn-base-defense: crime {crime.Kind} culprit={crime.Culprit} faction={crime.Faction} amount={crime.Amount} tick={crime.Tick}");
    }

    public void BountyPaid(World world, in BountyPayment payment) =>
        Console.WriteLine(
            $"vzn-base-defense: bounty paid claimant={payment.Claimant} target={payment.Target} " +
            $"payingFaction={payment.PayingFaction} amount={payment.Amount} tick={payment.Tick}");

    public void Hash(ref StateHasher hasher)
    {
        hasher.Add(_lastBooking.Count);
        foreach (var kv in _lastBooking.OrderBy(k => k.Key.Slot).ThenBy(k => k.Key.Generation))
        {
            hasher.Add(kv.Key.Slot);
            hasher.Add(kv.Key.Generation);
            hasher.Add(kv.Value);
        }
        hasher.Add(_daily.Count);
        foreach (var kv in _daily.OrderBy(k => k.Key))
        {
            hasher.Add(kv.Key);
            hasher.Add(kv.Value.Day);
            hasher.Add(kv.Value.Total);
        }
    }

    public void Write(Stream stream)
    {
        using var w = new BinaryWriter(stream, System.Text.Encoding.UTF8, leaveOpen: true);
        w.Write(1); // format version
        w.Write(_lastBooking.Count);
        foreach (var kv in _lastBooking)
        {
            w.Write(kv.Key.Slot);
            w.Write(kv.Key.Generation);
            w.Write(kv.Value);
        }
        w.Write(_daily.Count);
        foreach (var kv in _daily)
        {
            w.Write(kv.Key);
            w.Write(kv.Value.Day);
            w.Write(kv.Value.Total);
        }
    }

    public void Read(Stream stream)
    {
        using var r = new BinaryReader(stream, System.Text.Encoding.UTF8, leaveOpen: true);
        if (r.ReadInt32() != 1) return;
        _lastBooking.Clear();
        int n = r.ReadInt32();
        for (int i = 0; i < n; i++)
            _lastBooking[new CharacterId(r.ReadInt32(), r.ReadInt32())] = r.ReadInt64();
        _daily.Clear();
        int m = r.ReadInt32();
        for (int i = 0; i < m; i++)
        {
            int town = r.ReadInt32();
            _daily[town] = (r.ReadInt64(), r.ReadInt32());
        }
    }
}
