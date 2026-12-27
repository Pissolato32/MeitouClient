using Meitou.Data;
using Meitou.Data.Fcs;
using Meitou.Data.Gameplay;
using Meitou.Data.World;
using Meitou.Simulation;
using Meitou.Simulation.Factions;
using Meitou.Simulation.Population;
using SimWorld = Meitou.Simulation.World;

namespace Meitou.Tests.Simulation;

public class BossRespawnRegressionTests
{
    [Theory]
    [InlineData(false, false, false)]
    [InlineData(true, false, true)]
    [InlineData(true, true, false)]
    public void Obsolete_home_must_not_block_boss_respawn(
        bool hasPlatoon, bool replaced, bool expectedBlocked)
    {
        const string chiefId = "7-t";

        var chief = SyntheticTown.Rec(
            chiefId, FcsRecordType.Character, "Chief");

        chief.Bools["unique"] = true;
        chief.References["race"] =
            [SyntheticTown.Ref("1-t", 100)];

        var replacement = SyntheticTown.Rec(
            "51-t", FcsRecordType.Town, "Destroyed town");

        replacement.Ints["type"] = 2;
        replacement.Bools["residents override"] = true;
        replacement.References["faction"] =
            [SyntheticTown.Ref("20-t")];

        replacement.References["residents"] =
            [SyntheticTown.Ref("12-t", 1)];

        var db = SyntheticTown.Database(
            residentSquads: 1,
            extra: [chief, replacement],
            changePatrol: patrol =>
                patrol.References["leader"] =
                    [SyntheticTown.Ref(chiefId, 1)]);

        var data = SyntheticTown.Data(db);

        using var population = new PopulationSystem(data);

        using var world = new SimWorld(
            new WorldSettings
            {
                Seed = 5,
                PublishSnapshots = false,
                Server = new ServerScaling
                {
                    BossRespawnHours = 168
                }
            },
            new OpenGroundWalkability(SyntheticTown.Ground));

        var respawn = new BossRespawn(population, data);

        world.Uniques.TryClaim(chiefId);
        world.Uniques.Died(chiefId, byPlayer: true);

        if (hasPlatoon)
        {
            world.Platoons.Add(new Platoon
            {
                Id = world.Platoons.NextId(),
                Origin = 0,
                TemplateId = "10-t",
                Faction = data.FactionIndex("20-t"),
                Key = 1,
                Size = 10,
                State = PlatoonState.Unloaded,
                BaseTown = "30-t",
                Persistent = true,
                Stored = new StoredSquad
                {
                    Name = "Original HQ",
                    Pinned = true
                }
            });
        }

        if (replaced)
        {
            data.SetReplacement(
                0, TownData.From(db.Find("51-t")!));
        }

        respawn.Step(world);

        world.GameHours += 1440;

        respawn.Step(world);

        bool blocked = world.Uniques.Find(chiefId)
            is { Away: true };

        Assert.Equal(expectedBlocked, blocked);
    }
}
