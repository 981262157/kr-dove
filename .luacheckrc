-- Luacheck configuration for Kingdom Rush Dove Co-op (LÖVE 11.5 / LuaJIT)
std = "luajit"

-- 仅严格检查联机新增模块与测试脚本；Dove 原版大库可按需单独指定
include_files = {
    "coop/**/*.lua",
    "tests/**/*.lua",
}

globals = {
    -- LÖVE 11.5 引擎全局
    "love",

    -- Dove 工程常见全局常量与模块约定（按实际接入逐步补充）
    "DIFFICULTY_EASY",
    "DIFFICULTY_NORMAL",
    "DIFFICULTY_HARD",
    "DIFFICULTY_IMPOSSIBLE",
    "Z_SCREEN_FIXED",
    "Z_GUI",
    "SYSTEM_EVENT_ENEMY_REACHED_GOAL",
    "simulation",
    "game_gui",
}

ignore = {
    "212", -- unused argument (常见于回调函数签名如 on_update(dt, ts, store))
    "611", -- line contains only whitespace
    "612", -- trailing whitespace
    "614", -- trailing whitespace in a comment
}

max_line_length = 160
