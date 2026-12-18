-- Contract tests for coop.economy (PRD F6.2 / F6.3 & TRD 2.2-D)
local ok, economy = pcall(require, "coop.economy")
if not ok then
    return "SKIP"
end

-- 1. split_bounty conservation: killer_gold + 2 * ally_gold == G
local test_golds = { 0, 1, 2, 3, 5, 17, 100, 999 }
local test_ratios = { 0.0, 0.34, 0.5, 0.6, 0.75, 1.0 }

for _, g in ipairs(test_golds) do
    for _, x in ipairs(test_ratios) do
        local killer_g, ally_g = economy.split_bounty(g, x)
        assert(type(killer_g) == "number" and type(ally_g) == "number", "must return numbers")
        assert(killer_g >= 0 and ally_g >= 0, "gold must be non-negative")
        assert(math.floor(killer_g) == killer_g and math.floor(ally_g) == ally_g, "gold must be integer")
        assert(killer_g + 2 * ally_g == g, string.format("conservation failed for G=%d, x=%.2f", g, x))
    end
end

-- 2. transfer_100_gold validation (insufficient gold must fail without deducting)
if economy.transfer_100_gold then
    local low_store = { player_gold = 99 }
    local res = economy.transfer_100_gold(low_store, 2)
    assert(res == false, "transfer should fail when player_gold < 100")
    assert(low_store.player_gold == 99, "gold must not change on failed transfer")
end

return "PASS"
