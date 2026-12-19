-- Pure Lua unit test runner for kr co-op modules
package.path = "./?.lua;./?/init.lua;./tests/unit/?.lua;" .. package.path

local test_files = {
    "tests/unit/test_economy_contract.lua",
    "tests/unit/test_ui_layout.lua",
}

local passed, failed, skipped = 0, 0, 0

for _, path in ipairs(test_files) do
    local chunk, load_err = loadfile(path)
    if not chunk then
        failed = failed + 1
        io.stderr:write(string.format("[FAIL] load %s: %s\n", path, tostring(load_err)))
    else
        local ok, status_or_err = pcall(chunk)
        if not ok then
            failed = failed + 1
            io.stderr:write(string.format("[FAIL] %s: %s\n", path, tostring(status_or_err)))
        elseif status_or_err == "SKIP" then
            skipped = skipped + 1
            print(string.format("[SKIP] %s (module not implemented yet)", path))
        else
            passed = passed + 1
            print(string.format("[PASS] %s", path))
        end
    end
end

print(string.format("Unit summary: %d passed, %d skipped, %d failed", passed, skipped, failed))
if failed > 0 then
    os.exit(1)
end
os.exit(0)
