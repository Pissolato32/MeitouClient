using static Meitou.Tests.Bodies.BodyFixtures;

namespace Meitou.Tests.Bodies;

/// <summary>
/// Medic triage (<c>BodyOptions.MedicTriage</c>, off by default): with a limited kit, a critical chest is bandaged before a lightly hurt head;
/// off, part order (head first) is the original's.
/// </summary>
public class MedicTriageTests
{
    const int ChestIx = 1;

    static global::Meitou.Simulation.Bodies.MedicalState Hurt()
    {
        var body = Healthy();
        var head = body.Parts[HeadIx];
        var chest = body.Parts[ChestIx];
        head.Flesh = head.MaxHp * 0.8f;    // lightly hurt, room for more than the kit amount
        chest.Flesh = chest.MaxHp * 0.1f;  // critical
        return body;
    }

    [Fact]
    public void Triage_bandages_the_critical_chest_before_the_lightly_hurt_head()
    {
        var body = Hurt();

        body.Bandage(10f, false, Human, true, out int touched);

        Assert.Equal(1, touched);
        Assert.Equal(10f, body.Parts[ChestIx].Bandage);
        Assert.Equal(0f, body.Parts[HeadIx].Bandage);
    }

    [Fact]
    public void Without_triage_part_order_bandages_the_head_first()
    {
        var body = Hurt();

        body.Bandage(10f, false, Human, false, out int touched);

        Assert.Equal(1, touched);
        Assert.Equal(10f, body.Parts[HeadIx].Bandage);
        Assert.Equal(0f, body.Parts[ChestIx].Bandage);
    }

    [Fact]
    public void Triage_is_off_by_default()
    {
        var body = Hurt();

        body.Bandage(10f, false, Human, out _);

        Assert.Equal(10f, body.Parts[HeadIx].Bandage);
        Assert.Equal(0f, body.Parts[ChestIx].Bandage);
        Assert.False(global::Meitou.Simulation.Bodies.BodyOptions.Default.MedicTriage);
    }
}
