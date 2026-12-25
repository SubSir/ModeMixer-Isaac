local mod = RegisterMod("Mode Mixer", 1)
local game = Game()
local sfx = SFXManager()
local json = require("json")

-- Built-in special game modes (SeedEffect IDs). All 3 can stack simultaneously!
local MODE_DEFS = {
    {
        key = "christmas",
        name = "Christmas",
        short = "XMAS",
        tag = "H0H0 H0H0",
        seed = 54, -- SeedEffect.SEED_CHRISTMAS
        accent = { 0.90, 0.26, 0.26, 1 },
        info = "Christmas tree & presents on floors 1-8, snow & holiday music.",
    },
    {
        key = "crime",
        name = "Crime",
        short = "CRIME",
        tag = "V1CE BSMT",
        seed = 80, -- Repentance+ CrimeMode
        accent = { 0.30, 0.64, 0.98, 1 },
        info = "Guns, ammo, wanted stars & police ambushes.",
    },
    {
        key = "gfuel",
        name = "G FUEL",
        short = "GFUEL",
        tag = "GFVE LLLL",
        seed = 79, -- SeedEffect.SEED_G_FUEL
        accent = { 0.34, 0.86, 0.44, 1 },
        info = "G FUEL cans every floor, gun tears & explosions.",
    },
}

local OPTION_DEFS = {
    {
        key = "autoShip",
        name = "Auto-ship presents",
        tag = "Christmas+",
        accent = { 0.96, 0.74, 0.26, 1 },
        info = "Touch presents anywhere to ship them to the Christmas tree.",
    },
    {
        key = "treasurePool",
        name = "Treasure pool reward",
        tag = "Christmas+",
        accent = { 0.96, 0.74, 0.26, 1 },
        info = "Tree gives real Treasure Room pool items instead of fixed 8.",
    },
}

local ROWS = {}
for _, m in ipairs(MODE_DEFS) do
    m.kind = "mode"
    table.insert(ROWS, m)
end
for _, o in ipairs(OPTION_DEFS) do
    o.kind = "option"
    table.insert(ROWS, o)
end

-- Hardcoded floor 1-8 reward collectible IDs in official ChristmasMode.
local VANILLA_TREE_REWARDS = {
    [544] = true, -- Pointy Rib (Candy Cane)
    [362] = true, -- Lil Chest (Stocking)
    [530] = true, -- Death's List (Naughty List)
    [658] = true, -- Giant Cell (North Pole)
    [150] = true, -- Tough Love (Christmas Love)
    [436] = true, -- Milk! (Eggnog)
    [515] = true, -- Mystery Gift
    [418] = true, -- Fruit Cake
}

local ENTITY_PRESENT = 894
local ENTITY_TREE_TYPE = 960
local ENTITY_TREE_VARIANT = 10

local cfg = {
    christmas = false,
    crime = false,
    gfuel = false,
    autoShip = true,
    treasurePool = true,
    runState = { seed = 0, stageKey = 0, queue = {}, replaced = false },
}

if mod:HasData() then
    local ok, d = pcall(json.decode, mod:LoadData())
    if ok and type(d) == "table" then
        for k, v in pairs(cfg) do
            if type(d[k]) == type(v) then cfg[k] = d[k] end
        end
    end
end

local function save()
    mod:SaveData(json.encode(cfg))
end

local function readActiveModes()
    local seeds = game:GetSeeds()
    return {
        christmas = seeds:HasSeedEffect(54),
        crime = seeds:HasSeedEffect(80),
        gfuel = seeds:HasSeedEffect(79),
    }
end

local function modesEqual(a, b)
    return a.christmas == b.christmas and a.crime == b.crime and a.gfuel == b.gfuel
end

local function describeModes(m, useShort)
    local list = {}
    for _, def in ipairs(MODE_DEFS) do
        if m[def.key] then
            table.insert(list, useShort and def.short or def.name)
        end
    end
    if #list == 0 then return useShort and "NORMAL" or "Normal" end
    return table.concat(list, " + ")
end

local function accentForModes(m)
    local active = {}
    for _, def in ipairs(MODE_DEFS) do
        if m[def.key] then table.insert(active, def) end
    end
    if #active == 0 then return { 0.92, 0.55, 0.22, 1 } end
    if #active == 1 then return active[1].accent end
    return { 0.98, 0.78, 0.28, 1 } -- Gold accent when stacking multiple modes
end

local function applyModeSeeds(target)
    local seeds = game:GetSeeds()
    for _, def in ipairs(MODE_DEFS) do
        if not target[def.key] and seeds:HasSeedEffect(def.seed) then
            seeds:RemoveSeedEffect(def.seed)
        end
    end
    for _, def in ipairs(MODE_DEFS) do
        if target[def.key] then
            seeds:RemoveBlockingSeedEffects(def.seed)
            if not seeds:HasSeedEffect(def.seed) then
                seeds:AddSeedEffect(def.seed)
            end
        end
    end
end

-- UI ------------------------------------------------------------------------

local pixel = Sprite()
pixel:Load("gfx/modeswitcher/pixel.anm2", true)
pixel:Play("Idle", true)

local font = Font()
font:Load("font/pftempestasevencondensed.fnt")
if not font:IsLoaded() then font:Load("font/terminus.fnt") end

local BG = { 0.08, 0.06, 0.05, 0.90 }
local TRACK = { 0.28, 0.22, 0.19, 1 }
local HILITE = { 1, 1, 1, 0.08 }
local TEXT = KColor(0.95, 0.90, 0.82, 1)
local DIM = KColor(0.60, 0.55, 0.50, 1)

local function kcolor(c, a)
    return KColor(c[1], c[2], c[3], a or c[4] or 1)
end

local function rect(x, y, w, h, c)
    pixel.Scale = Vector(w, h)
    pixel.Color = Color(c[1], c[2], c[3], c[4], 0, 0, 0)
    pixel:Render(Vector(x, y), Vector.Zero, Vector.Zero)
end

local function text(s, x, y, c)
    font:DrawString(s, x, y, c, 0, false)
end

local function textRight(s, right, y, c)
    text(s, right - font:GetStringWidth(s), y, c)
end

local open = false
local sel = 1
local draft = { christmas = false, crime = false, gfuel = false }
local swallowEsc = false
local swallowSpace = false
local toastTitle, toastSub, toastAccent, toastUntil = nil, nil, nil, 0
local autoSyncing = false
local pendingRestart = false

local FOOTER_IDLE = "Left/Right toggle   Enter apply & restart   Esc close"
local FOOTER_DIRTY = "Pending changes!   Press Enter to apply & restart"

local PANEL_W = 280
for _, r in ipairs(ROWS) do
    PANEL_W = math.max(PANEL_W, font:GetStringWidth(r.info) + 20)
end
PANEL_W = math.max(PANEL_W, font:GetStringWidth(FOOTER_IDLE) + 20, font:GetStringWidth(FOOTER_DIRTY) + 20)

local function showToast(title, sub, accent, ms)
    toastTitle = title
    toastSub = sub
    toastAccent = accent or { 0.92, 0.55, 0.22, 1 }
    toastUntil = Isaac.GetTime() + (ms or 2200)
end

-- Christmas+ Runtime State --------------------------------------------------

local shippedQueue = {}       -- list of present variants waiting to drop at the Christmas tree
local shippedCount = 0        -- how many shipped this floor (for toast feedback)
local nextDropFrame = 0       -- stagger drops at the tree for satisfying chain pickup
local replacedTreeFloor = nil -- stage key where we already swapped the tree reward to POOL_TREASURE

local function currentStageKey()
    local level = game:GetLevel()
    return level:GetStage() * 100 + level:GetStageType()
end

local function persistRunState()
    cfg.runState = {
        seed = game:GetSeeds():GetStartSeed(),
        stageKey = currentStageKey(),
        queue = shippedQueue,
        replaced = (replacedTreeFloor == currentStageKey()),
    }
    save()
end

local function resetFloorState()
    shippedQueue = {}
    shippedCount = 0
    nextDropFrame = 0
    replacedTreeFloor = nil
end

local function restoreRunState()
    local st = cfg.runState
    local curSeed = game:GetSeeds():GetStartSeed()
    local curStage = currentStageKey()
    if type(st) == "table" and st.seed == curSeed and st.stageKey == curStage then
        shippedQueue = type(st.queue) == "table" and st.queue or {}
        shippedCount = #shippedQueue
        replacedTreeFloor = st.replaced and curStage or nil
    else
        resetFloorState()
    end
end

local function isChristmasActive()
    return game:GetSeeds():HasSeedEffect(54)
end

-- 1) Auto-ship presents: touch a present in any non-tree room -> ship it to the Christmas tree.
--    When back in the tree room, drop queued presents one by one under the tree.
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
    if not cfg.autoShip or not isChristmasActive() then return end

    local inMirror = game:GetRoom():IsMirrorWorld()
    local trees = Isaac.FindByType(ENTITY_TREE_TYPE, ENTITY_TREE_VARIANT)
    if #trees > 0 and not inMirror then
        -- We are in the real-world Christmas tree room: deliver any shipped presents one at a time.
        if #shippedQueue > 0 and game:GetFrameCount() >= nextDropFrame then
            local tree = trees[1]
            local variant = table.remove(shippedQueue, 1)
            local dropPos = tree.Position + Vector(0, 12)
            Isaac.Spawn(ENTITY_PRESENT, variant, 0, dropPos, Vector.Zero, nil)
            Isaac.Spawn(EntityType.ENTITY_EFFECT, EffectVariant.POOF01, 0, dropPos, Vector.Zero, nil)
            nextDropFrame = game:GetFrameCount() + 8
        end
        return
    end

    -- Non-tree room: check if any player touches or picks up a present.
    local presents = Isaac.FindByType(ENTITY_PRESENT)
    if #presents == 0 then return end

    for _, p in ipairs(presents) do
        if p:Exists() and not p:IsDead() and not p.Parent then
            local touched = false
            for i = 0, game:GetNumPlayers() - 1 do
                local player = Isaac.GetPlayer(i)
                if player and player.Position:Distance(p.Position) < 34 then
                    touched = true
                    break
                end
            end
            if touched then
                table.insert(shippedQueue, p.Variant)
                shippedCount = shippedCount + 1
                Isaac.Spawn(EntityType.ENTITY_EFFECT, EffectVariant.POOF01, 0, p.Position, Vector.Zero, nil)
                sfx:Play(SoundEffect.SOUND_THUMBSUP, 0.7, 0, false, 1.15)
                p:Remove()
                showToast(
                    "PRESENT SHIPPED",
                    ("Waiting at Christmas Tree (%d queued)"):format(#shippedQueue),
                    MODE_DEFS[1].accent,
                    1600
                )
            end
        end
    end
end)

-- 2) Treasure pool reward: when the Christmas tree spawns its floor reward pedestal,
--    morph it into a genuine Treasure Room pool item (POOL_TREASURE).
mod:AddCallback(ModCallbacks.MC_POST_PICKUP_INIT, function(_, pickup)
    if not cfg.treasurePool or not isChristmasActive() then return end
    if pickup.Variant ~= PickupVariant.PICKUP_COLLECTIBLE then return end
    if not VANILLA_TREE_REWARDS[pickup.SubType] then return end

    local stageKey = currentStageKey()
    if replacedTreeFloor == stageKey then return end

    local trees = Isaac.FindByType(ENTITY_TREE_TYPE, ENTITY_TREE_VARIANT)
    if #trees == 0 then return end

    -- Confirm it spawned right under the Christmas tree (avoids touching D6 rerolls or Mystery Gift elsewhere).
    if pickup.Position:Distance(trees[1].Position) > 90 then return end

    replacedTreeFloor = stageKey
    local pool = game:GetItemPool()
    local item = pool:GetCollectible(ItemPoolType.POOL_TREASURE, true, pickup.InitSeed)
    if item and item > 0 then
        pickup:Morph(EntityType.ENTITY_PICKUP, PickupVariant.PICKUP_COLLECTIBLE, item, true, false, false)
    end
end, PickupVariant.PICKUP_COLLECTIBLE)

mod:AddCallback(ModCallbacks.MC_POST_NEW_LEVEL, function()
    resetFloorState()
    persistRunState()
end)

mod:AddCallback(ModCallbacks.MC_PRE_GAME_EXIT, function()
    persistRunState()
end)

-- Mode Switching & Persistence ----------------------------------------------

local function applyDraftAndRestart()
    cfg.christmas = draft.christmas
    cfg.crime = draft.crime
    cfg.gfuel = draft.gfuel
    save()
    open = false

    local cur = readActiveModes()
    if modesEqual(cur, cfg) then
        showToast("MODE: " .. describeModes(cur, true), "Already active", accentForModes(cur), 1400)
        return
    end

    applyModeSeeds(cfg)
    autoSyncing = true
    pendingRestart = true
end

mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, function(_, isContinued)
    pendingRestart = false
    if isContinued then
        restoreRunState()
    else
        resetFloorState()
        persistRunState()
    end

    if game.Challenge ~= Challenge.CHALLENGE_NULL then
        autoSyncing = false
        return
    end

    local cur = readActiveModes()
    if not isContinued and not modesEqual(cur, cfg) then
        if not autoSyncing then
            applyModeSeeds(cfg)
            autoSyncing = true
            pendingRestart = true
            return
        end
    end

    if autoSyncing then
        autoSyncing = false
        local activeCount = (cur.christmas and 1 or 0) + (cur.crime and 1 or 0) + (cur.gfuel and 1 or 0)
        local sub = activeCount == 0 and "Vanilla run"
            or (activeCount >= 2 and ("Stacked " .. activeCount .. " modes!") or "Mode active")
        showToast("MODE: " .. describeModes(cur, true), sub, accentForModes(cur), 2400)
    elseif not isContinued and (cur.christmas or cur.crime or cur.gfuel) then
        showToast("MODE: " .. describeModes(cur, true), "Active", accentForModes(cur), 1800)
    end
end)

-- Panel & HUD Drawing -------------------------------------------------------

local function drawPanel()
    local cur = readActiveModes()
    local picked = ROWS[sel]
    local dirty = not modesEqual(draft, cur)
    local topAccent = dirty and { 0.98, 0.78, 0.28, 1 } or picked.accent

    local W, ROW = PANEL_W, 17
    local GAP = 6
    local H = 32 + #ROWS * ROW + GAP + 34
    local x = math.floor((Isaac.GetScreenWidth() - W) / 2)
    local y = math.floor((Isaac.GetScreenHeight() - H) / 2)

    rect(x, y, W, H, BG)
    rect(x, y, W, 2, topAccent)
    text("MODE MIXER", x + 10, y + 8, kcolor(topAccent))
    textRight("now: " .. describeModes(cur, true), x + W - 10, y + 8, kcolor(accentForModes(cur)))
    rect(x + 10, y + 24, W - 20, 1, TRACK)

    for i, r in ipairs(ROWS) do
        local extraY = (i > #MODE_DEFS) and GAP or 0
        if i == #MODE_DEFS + 1 then
            rect(x + 10, y + 30 + (i - 1) * ROW + 1, W - 20, 1, TRACK)
        end
        local ry = y + 30 + (i - 1) * ROW + extraY
        local isSel = (i == sel)
        local val
        if r.kind == "mode" then
            val = draft[r.key]
        else
            val = cfg[r.key]
        end
        local changed = (r.kind == "mode" and draft[r.key] ~= cur[r.key])

        if isSel then
            rect(x + 4, ry - 2, W - 8, ROW, HILITE)
            rect(x + 4, ry - 2, 2, ROW, r.accent)
            text(">", x + 10, ry, kcolor(r.accent))
        end

        text(r.name, x + 20, ry, val and kcolor(r.accent) or TEXT)
        if r.kind == "mode" then
            text(r.tag, x + 115, ry, DIM)
        end

        local status = val and "ON" or "OFF"
        local statusColor = val and kcolor(r.accent) or DIM
        if changed then
            status = "-> " .. status
            statusColor = kcolor({ 0.98, 0.78, 0.28, 1 })
        end
        textRight(status, x + W - 10, ry, statusColor)
    end

    local infoY = y + 30 + #ROWS * ROW + GAP + 3
    rect(x + 10, infoY - 3, W - 20, 1, TRACK)
    text(picked.info, x + 10, infoY + 1, DIM)

    local fy = y + H - 15
    text(dirty and FOOTER_DIRTY or FOOTER_IDLE, x + 10, fy, dirty and kcolor({ 0.98, 0.78, 0.28, 1 }) or DIM)
end

local function drawToast()
    if not toastTitle or Isaac.GetTime() >= toastUntil then return end
    local sub = toastSub or ""
    local W = math.max(156, font:GetStringWidth(toastTitle) + 24, font:GetStringWidth(sub) + 24)
    local H = 28
    local x = math.floor((Isaac.GetScreenWidth() - W) / 2)
    local y = Isaac.GetScreenHeight() - H - 14

    rect(x, y, W, H, BG)
    rect(x, y, 2, H, toastAccent)
    text(toastTitle, x + 10, y + 4, kcolor(toastAccent))
    if sub ~= "" then
        text(sub, x + 10, y + 15, TEXT)
    end
end

-- Subtle badge left of minimap (sits cleanly above Speedup's Real clock). Hidden in Normal mode.
local function drawBadge()
    if not game:GetHUD():IsVisible() then return end
    local cur = readActiveModes()
    if not (cur.christmas or cur.crime or cur.gfuel) then return end
    textRight(describeModes(cur, true), Isaac.GetScreenWidth() - 86, 21, kcolor(accentForModes(cur), 0.75))
end

local function pressed(key)
    return Input.IsButtonTriggered(key, 0)
end

mod:AddCallback(ModCallbacks.MC_POST_RENDER, function()
    if pendingRestart then
        pendingRestart = false
        Isaac.ExecuteCommand("restart")
        return
    end
    if swallowEsc and not Input.IsButtonPressed(Keyboard.KEY_ESCAPE, 0) then
        swallowEsc = false
    end
    if swallowSpace and not Input.IsButtonPressed(Keyboard.KEY_SPACE, 0) then
        swallowSpace = false
    end
    if game:IsPaused() or (ModConfigMenu and ModConfigMenu.IsVisible) then return end

    -- Close our panel cleanly if user opens Speedup's panel (\) so panels never overlap.
    if open and pressed(Keyboard.KEY_BACKSLASH) then
        open = false
        return
    end

    drawBadge()

    if pressed(Keyboard.KEY_SLASH) then
        open = not open
        if open then
            local cur = readActiveModes()
            draft.christmas = cur.christmas
            draft.crime = cur.crime
            draft.gfuel = cur.gfuel
        end
    end

    if open and pressed(Keyboard.KEY_ESCAPE) then
        open = false
        swallowEsc = true
    end

    if open then
        if pressed(Keyboard.KEY_UP) or pressed(Keyboard.KEY_W) then
            sel = (sel - 2) % #ROWS + 1
        elseif pressed(Keyboard.KEY_DOWN) or pressed(Keyboard.KEY_S) then
            sel = sel % #ROWS + 1
        elseif pressed(Keyboard.KEY_LEFT) or pressed(Keyboard.KEY_RIGHT) or pressed(Keyboard.KEY_SPACE) then
            if Input.IsButtonPressed(Keyboard.KEY_SPACE, 0) then
                swallowSpace = true
            end
            local r = ROWS[sel]
            if r.kind == "mode" then
                draft[r.key] = not draft[r.key]
            else
                cfg[r.key] = not cfg[r.key]
                save()
            end
        elseif pressed(Keyboard.KEY_ENTER) or pressed(Keyboard.KEY_KP_ENTER) then
            applyDraftAndRestart()
            return
        end
        drawPanel()
        return
    end

    drawToast()
end)

local BLOCKED = {
    [ButtonAction.ACTION_SHOOTLEFT] = true,
    [ButtonAction.ACTION_SHOOTRIGHT] = true,
    [ButtonAction.ACTION_SHOOTUP] = true,
    [ButtonAction.ACTION_SHOOTDOWN] = true,
    [ButtonAction.ACTION_UP] = true,
    [ButtonAction.ACTION_DOWN] = true,
    [ButtonAction.ACTION_LEFT] = true,
    [ButtonAction.ACTION_RIGHT] = true,
    [ButtonAction.ACTION_ITEM] = true,
    [ButtonAction.ACTION_PAUSE] = true,
    [ButtonAction.ACTION_MENUBACK] = true,
    [ButtonAction.ACTION_MENUCONFIRM] = true,
}

mod:AddCallback(ModCallbacks.MC_INPUT_ACTION, function(_, _, hook, action)
    if (open or swallowEsc or swallowSpace) and BLOCKED[action] then
        if hook == InputHook.GET_ACTION_VALUE then return 0 end
        return false
    end
end)

if ModConfigMenu then
    local CAT = "Mode Mixer"
    if ModConfigMenu.GetCategoryIDByName(CAT) ~= nil then
        ModConfigMenu.RemoveCategory(CAT)
    end
    for _, r in ipairs(ROWS) do
        ModConfigMenu.AddSetting(CAT, {
            Type = ModConfigMenu.OptionType.BOOLEAN,
            Default = cfg[r.key],
            CurrentSetting = function() return cfg[r.key] end,
            Display = function() return r.name .. ": " .. (cfg[r.key] and "ON" or "OFF") end,
            OnChange = function(v)
                cfg[r.key] = v
                save()
                if r.kind == "mode" then
                    applyModeSeeds(cfg)
                    autoSyncing = true
                    pendingRestart = true
                end
            end,
            Info = { r.info },
        })
    end
end
