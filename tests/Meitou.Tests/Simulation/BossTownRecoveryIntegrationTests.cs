using System.Numerics;
using Meitou.Data.Fcs;
using Meitou.Data.Gameplay;
using Meitou.Data.World;
using Meitou.Simulation;
using Meitou.Simulation.Factions;
using Meitou.Simulation.Population;
using SimWorld = Meitou.Simulation.World;

namespace Meitou.Tests.Simulation;

public class BossTownRecoveryIntegrationTests
{
    [Theory]
    [InlineData(true, 168, false, false, true)]
    [InlineData(false, 168, false, false, false)]
    [InlineData(true, 0, false, false, false)]
    [InlineData(true, 168, true, false, false)]
    [InlineData(true, 168, false, true, false)]
    public void Recover_town_only_when_allowed(
        bool enabled,
        int hours,
        bool noTakeovers,
        bool dead,
        bool expected)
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

        var destroyed = SyntheticTown.Rec(
            "51-t", FcsRecordType.Town, "Destroyed town");

        destroyed.Ints["type"] = 2;
        destroyed.Floats["size radius"] = 300;
        destroyed.Bools["residents override"] = true;

        destroyed.References["faction"] =
            [SyntheticTown.Ref("20-t")];

        destroyed.References["residents"] =
            [SyntheticTown.Ref("12-t", 1)];

        destroyed.References["world state"] =
            [SyntheticTown.Ref("91-t", 0)];

        var db = SyntheticTown.Database(
            residentSquads: 1,
            extra: [chief, alive, destroyed],
            changePatrol: patrol =>
                patrol.References["leader"] =
                    [SyntheticTown.Ref(chiefId, 1)],
            changeTown: town =>
                town.References["override town"] =
                    [SyntheticTown.Ref("51-t")]);

        var data = SyntheticTown.Data(db);

        data.SetReplacement(
            0, TownData.From(db.Find("51-t")!));

        var walk = new OpenGroundWalkability(
            SyntheticTown.Ground);

        using var world = new SimWorld(
            new WorldSettings
            {
                Seed = 3,
                PublishSnapshots = false,
                Server = new ServerScaling
                {
                    BossRespawnHours = hours,
                    BossTownRecovery = enabled,
                    NoTakeovers = noTakeovers
                }
            },
            walk,
            SyntheticTown.Standard(
                data, walk,
                StandardParts.Population |
                StandardParts.Movement,
                new PopulationSettings
                {
                    CheckEveryTicks = 1,
                    UnloadGraceSeconds = 1,
                    OffscreenOverrides = true
                }).Systems);

        if (dead)
        {
            world.Uniques.TryClaim(chiefId);
            world.Uniques.Died(chiefId, byPlayer: true);
        }

        world.Commands.Enqueue(
            new FocusCommand(
                new Vector3(-50000, 0, -50000))
            { Tick = world.Tick });

        world.RunTicks(180);

        Assert.Equal(
            expected ? null : "51-t",
            data.Sites[0].Replacement?.Id);
    }
}
