using Meitou.Data.Gameplay.Bodies;
using Meitou.Simulation.Bodies;
using static Meitou.Tests.Bodies.BodyFixtures;

namespace Meitou.Tests.Bodies;

public class RobotRepairRegressionTests
{
    static readonly RaceData Robot = new()
    {
        StringId = "vzn-test-robot",
        Name = "Test Skeleton",
        IsRobot = true,
        Anatomy = Human.Anatomy,
    };

    [Theory]
    [InlineData(0f)]
    [InlineData(5f)]
    [InlineData(10f)]
    [InlineData(25f)]
    public void Treated_stump_does_not_request_repair(float wear)
    {
        var body = Healthy(Robot);
        var leg = body.Parts[RLeg];

        leg.Limb = LimbState.Stump;
        leg.Wear = wear;
        leg.Flesh = leg.MaxHp;
        leg.Bandage = 0;

        float score = body.FirstAidNeed(Robot, true, 100, 0);

        Assert.True(float.IsFinite(score));
        Assert.Equal(0f, score);
        Assert.False(body.NeedsAid(Robot, true));
    }

    [Theory]
    [InlineData(0f)]
    [InlineData(5f)]
    [InlineData(10f)]
    public void Damaged_stump_can_be_repaired(float wear)
    {
        var body = Healthy(Robot);
        var leg = body.Parts[RLeg];

        leg.Limb = LimbState.Stump;
        leg.Wear = wear;
        leg.Flesh = leg.MaxHp - 5f;
        leg.Bandage = 0;

        float before = body.FirstAidNeed(Robot, true, 100, 0);

        Assert.True(float.IsFinite(before));
        Assert.True(before > MedicalState.AidNeedFloor);
        Assert.True(body.NeedsAid(Robot, true));

        body.Bandage(100f, true, Robot, out _);

        Assert.False(body.NeedsAid(Robot, true));
        Assert.Equal(0f, body.FirstAidNeed(Robot, true, 100, 0));
    }

    [Fact]
    public void Healthy_robot_needs_no_repair()
    {
        var body = Healthy(Robot);

        Assert.Equal(0f, body.FirstAidNeed(Robot, true, 100, 0));
    }

    [Fact]
    public void Damaged_original_leg_keeps_normal_repair_score()
    {
        var body = Healthy(Robot);
        var leg = body.Parts[RLeg];

        leg.Flesh = leg.MaxHp * 0.5f;

        Assert.Equal(0.25f,
            body.FirstAidNeed(Robot, true, 100, 0), 5);
    }

    [Fact]
    public void Missing_leg_does_not_hide_other_damage()
    {
        var body = Healthy(Robot);
        var leg = body.Parts[RLeg];

        leg.Limb = LimbState.Stump;
        leg.Wear = 25f;
        leg.Flesh = leg.MaxHp;

        var head = body.Parts[HeadIx];
        head.Flesh = head.MaxHp * 0.5f;

        Assert.Equal(0.5f,
            body.FirstAidNeed(Robot, true, 100, 0), 5);
    }
}
