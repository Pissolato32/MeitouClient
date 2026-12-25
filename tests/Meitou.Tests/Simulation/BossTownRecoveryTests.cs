using Meitou.Data.Fcs;
using Meitou.Data.Gameplay;
using Meitou.Simulation.Population;

namespace Meitou.Tests.Simulation;

public class BossTownRecoveryTests
{
    [Theory]
    [InlineData(false, true, false, false, false, null)]
    [InlineData(true, false, false, false, false, null)]
    [InlineData(true, true, false, false, true, null)]
    [InlineData(true, true, true, false, true, "52-t")]
    [InlineData(true, true, false, true, false, null)]
    public void Recover_only_an_invalid_boss_override(
        bool bossAlive,
        bool eligible,
        bool alternative,
        bool complex,
        bool expected,
        string? expectedVersion)
    {
        const string chiefId = "7-t";

        var chief = SyntheticTown.Rec(
            chiefId, FcsRecordType.Character, "Chief");

        chief.Bools["unique"] = true;
        chief.References["race"] =
            [SyntheticTown.Ref("1-t", 100)];

        var alive = SyntheticTown.Rec(
            "91-t", FcsRecordType.WorldEventState, "Chief alive");

        alive.References["NPC is"] =
            [SyntheticTown.Ref(chiefId, 1)];

        if (complex)
            alive.Bools["player involvement"] = true;

        var other = SyntheticTown.Rec(
            "92-t", FcsRecordType.WorldEventState, "Other condition");

        var destroyed = SyntheticTown.Rec(
            "51-t", FcsRecordType.Town, "Destroyed town");

        destroyed.Ints["type"] = 2;
        destroyed.References["world state"] =
            [SyntheticTown.Ref("91-t", 0)];

        var another = SyntheticTown.Rec(
            "52-t", FcsRecordType.Town, "Other valid version");

        another.Ints["type"] = 2;
        another.References["world state"] =
            [SyntheticTown.Ref("92-t", 1)];

        var db = SyntheticTown.Database(
            residentSquads: 1,
            extra: [chief, alive, other, destroyed, another],
            changeTown: town =>
                town.References["override town"] =
                [
                    SyntheticTown.Ref("51-t"),
                    SyntheticTown.Ref("52-t")
                ]);

        var data = SyntheticTown.Data(db);
        data.SetReplacement(
            0, TownData.From(db.Find("51-t")!));

        var states = new PopulationTests.FixedStates();

        if (bossAlive)
            states.Holding.Add("91-t");

        if (alternative)
            states.Holding.Add("92-t");

        var overrides = new TownOverrides(db);

        bool result = overrides.TryBossRecovery(
            data.Sites[0],
            states,
            id => eligible && id == chiefId,
            out var version);

        Assert.Equal(expected, result);
        Assert.Equal(expectedVersion, version?.Id);
    }
}
