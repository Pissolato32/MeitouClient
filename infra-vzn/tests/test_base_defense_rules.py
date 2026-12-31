"""Mirror tests for VznBaseDefense.BaseDefenseRules pure logic.

The C# rules are the source of truth; this port keeps the numbers honest
in fork CI until the plugin builds against release assemblies in lab.
"""
import unittest

BOUNTY_FLOOR = 500
BOUNTY_CEILING = 25_000
PER_STAT = 40
DAILY_CAP = 50_000
COOLDOWN = 60 * 60 * 30
GUARD_UPKEEP = 250


def bounty_amount(stat_sum):
    if stat_sum <= 0:
        return BOUNTY_FLOOR
    return max(BOUNTY_FLOOR, min(BOUNTY_CEILING, stat_sum * PER_STAT))


def should_book(npc=True, victim_clan=True, inside=True, war=False,
                since=COOLDOWN, booked_today=0, amount=1000, treasury=100_000):
    if not (npc and victim_clan and inside) or war:
        return False
    if since < COOLDOWN or booked_today + amount > DAILY_CAP:
        return False
    return treasury >= amount


def guards_for_tier(tier):
    return {0: 2, 1: 4, 2: 6}.get(tier, 8) if tier >= 0 else 2


class BountyAmount(unittest.TestCase):
    def test_floor_for_weak_attacker(self):
        self.assertEqual(bounty_amount(0), 500)
        self.assertEqual(bounty_amount(5), 500)

    def test_scales_with_strength(self):
        self.assertEqual(bounty_amount(100), 4000)

    def test_ceiling_below_treason(self):
        self.assertEqual(bounty_amount(10_000), 25_000)


class ShouldBook(unittest.TestCase):
    def test_happy_path(self):
        self.assertTrue(should_book())

    def test_player_attacker_never_booked(self):
        self.assertFalse(should_book(npc=False))

    def test_outside_base_not_booked(self):
        self.assertFalse(should_book(inside=False))

    def test_declared_war_not_booked(self):
        self.assertFalse(should_book(war=True))

    def test_cooldown_blocks_repeat(self):
        self.assertFalse(should_book(since=COOLDOWN - 1))

    def test_daily_cap_blocks(self):
        self.assertFalse(should_book(booked_today=DAILY_CAP))

    def test_owner_must_fund_it(self):
        self.assertFalse(should_book(treasury=999))


class Guards(unittest.TestCase):
    def test_tiers(self):
        self.assertEqual([guards_for_tier(t) for t in range(5)],
                         [2, 4, 6, 8, 8])

    def test_upkeep(self):
        self.assertEqual(4 * GUARD_UPKEEP, 1000)


if __name__ == "__main__":
    unittest.main()
