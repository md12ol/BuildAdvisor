BA = BA or {}

local SETTINGS_FILE = "BuildAdvisor_settings.json"
local DETECT_INTERVAL_MS = 200
local HIGHLIGHT_INTERVAL_MS = 1000
-- A screen that has just opened, or whose plan or pending class has just changed, fills its lists over the next
-- frames: it is highlighted at once and then every FAST_HIGHLIGHT_MS for FAST_WINDOW_MS, not once a second.
local FAST_HIGHLIGHT_MS, FAST_WINDOW_MS = 150, 2000

BA.Settings = { Hotkey = "F7", AutoOpen = true, Highlight = true, ShowAll = false, FontScale = 0.75, Choices = {},
                NamedBy = {}, Fresh = {}, ByHand = {}, UnsafeUiOnOldSE = false }

function BA.LoadSettings()
  local ok, raw = pcall(Ext.IO.LoadFile, SETTINGS_FILE)
  if ok and raw and raw ~= "" then
    local ok2, data = pcall(Ext.Json.Parse, raw)
    if ok2 and type(data) == "table" then
      for k, v in pairs(data) do BA.Settings[k] = v end
    end
  end
  for _, k in ipairs({ "Choices", "NamedBy", "Fresh", "ByHand" }) do
    if type(BA.Settings[k]) ~= "table" then BA.Settings[k] = {} end
  end
  -- F10 (hide UI) and F9 (photo mode) are game keys; move older saved settings to the new default
  if BA.Settings.Hotkey == "F10" or BA.Settings.Hotkey == "F9" then BA.Settings.Hotkey = "F7" end
end

function BA.SaveSettings()
  pcall(Ext.IO.SaveFile, SETTINGS_FILE, Ext.Json.Stringify(BA.Settings))
end

local function signature(ctx, buildId)
  if not ctx then return "none" end
  local p = { ctx.mode, ctx.uuid, ctx.level, ctx.name, ctx.origin, ctx.race and ctx.race.display, buildId,
              ctx.pendingClass and ctx.pendingClass.name, tostring(BA.Settings.ShowAll) }
  for _, c in ipairs(ctx.classes or {}) do p[#p + 1] = c.name .. (c.sub or "") .. c.level end
  for _, k in ipairs(BA.ABILITIES) do p[#p + 1] = ctx.abilities and ctx.abilities[k] end
  for k, v in pairs(ctx.racial or {}) do p[#p + 1] = k .. v end
  for i = 1, #p do p[i] = tostring(p[i]) end
  return table.concat(p, "|")
end

-- The player's build picks, saved per character. Settings.Choices holds them under the character's UUID in lower case
-- and, for a character without one yet and an older Loot Advisor, under "<origin>|<name>". What such a name entry is:
--   NamedBy[name]  it repeats the pick of the character with this UUID
--   Fresh[name]    picked in character creation: it goes to a new (level 1) character of that name
--   neither        saved by an older version: it goes to an older character of that name that has no pick
-- ByHand marks the picks made for a character with a class no build uses: any other pick does not count for it.
local TABLES = { "Choices", "NamedBy", "Fresh", "ByHand" }
local draft = nil -- the pick made on the open creation screen: { origin, named, entry, before = what it replaced }

local function nameKey(ctx) return BA.Norm(ctx.origin) .. "|" .. BA.Norm(ctx.name) end

local function entry(key)
  local e = {}
  for _, t in ipairs(TABLES) do e[t] = BA.Settings[t][key] end
  return e
end
local function put(key, e) for _, t in ipairs(TABLES) do BA.Settings[t][key] = e[t] end end

-- id: a build id, or nil to go back to no build
function BA.Choose(ctx, id)
  local named, creation = nameKey(ctx), ctx.mode == "Character Creation"
  local e = {}
  if id ~= nil then e = { Choices = id, ByHand = BA.UnusedClass(ctx) ~= nil or nil } end
  if ctx.uuid then put(ctx.uuid, e) end
  if id ~= nil then e = { Choices = id, ByHand = e.ByHand, NamedBy = ctx.uuid, Fresh = creation or nil } end
  if creation then
    draft = { origin = ctx.origin, named = named, entry = e,
              before = draft and draft.named == named and draft.before or entry(named) }
  end
  put(named, e)
  BA.SaveSettings()
end

-- A pick made on the creation screen follows the character's name while the player types it
local function followRename(ctx)
  if ctx.mode ~= "Character Creation" then draft = nil; return end
  local named, d = nameKey(ctx), draft
  if not d or d.named == named or d.origin ~= ctx.origin then return end
  put(d.named, d.before)
  draft = { origin = d.origin, named = named, entry = d.entry, before = entry(named) }
  put(named, d.entry)
  BA.SaveSettings()
end

-- Gives a name entry to the character it is for
local function adopt(ctx, named)
  local e, own = entry(named), BA.Settings.Choices[ctx.uuid]
  if e.Choices == nil or e.NamedBy ~= nil then return end
  local level = (ctx.level or 1) - (ctx.mode == "Level Up" and 1 or 0)
  if e.Fresh and level > 1 or not e.Fresh and (level <= 1 or own ~= nil) then return end
  put(ctx.uuid, { Choices = e.Choices, ByHand = e.ByHand })
  put(named, { Choices = e.Choices, ByHand = e.ByHand, NamedBy = ctx.uuid })
  BA.SaveSettings()
end

local function chosenBuild(ctx)
  followRename(ctx)
  local named = nameKey(ctx)
  -- a respec is level 1 again, which says nothing about the character
  if ctx.uuid and ctx.mode ~= "Respec" then adopt(ctx, named) end
  local e = entry(ctx.uuid or named)
  if ctx.mode == "Character Creation" and not e.Fresh then return nil end
  if BA.UnusedClass(ctx) and not e.ByHand then return nil end
  return e.Choices and BA.BuildById[e.Choices] and e.Choices or nil
end

local lastSig, lastCreation, lastAdvising
local lastDetect, lastHighlight, lastMenu, fastUntil = 0, 0, 0, 0
BA.Current = nil -- { ctx, build, analysis }

function BA.Refresh(force)
  local ok, ctx = pcall(BA.Detect)
  if not ok then ctx = nil; Ext.Utils.PrintWarning("[Build Advisor] detect failed: " .. tostring(ctx)) end

  local ranked, idx, analysis = {}, 1, nil
  if ctx then
    ranked = BA.RankBuilds(ctx, BA.Settings.ShowAll)
    local chosen = chosenBuild(ctx)
    if chosen then
      local found = false
      for i, e in ipairs(ranked) do if e.build and e.build.id == chosen then idx = i; found = true end end
      if not found then table.insert(ranked, { build = BA.BuildById[chosen], reason = "Your choice" }); idx = #ranked end
    end
    if ranked[idx] and ranked[idx].build then analysis = BA.Analyse(ctx, ranked[idx].build) end
  end
  BA.Current = { ctx = ctx, build = ranked[idx] and ranked[idx].build, analysis = analysis }

  -- Auto-show when a creation / respec / level-up screen with a build to follow appears, auto-hide when the screen
  -- closes. While it is open and the character turns to a class no build uses, only a window that opened by itself
  -- goes, and one the player closed does not come back.
  -- The hotkey (BA.UI.Toggle, F7 by default) still opens / closes the window at any time.
  local creation = BA.IsCreationMode(ctx)
  local advising = creation and analysis ~= nil
  if creation ~= lastCreation or advising ~= lastAdvising then
    local was = lastCreation
    lastCreation, lastAdvising = creation, advising
    if creation and not was then BA.UI.userClosed, BA.UI.autoOpened = false, false end
    if advising then
      if BA.Settings.AutoOpen and not BA.UI.userClosed then BA.UI.Show() end
    else
      BA.HL.Run(BA.HL.Clear)
      if was and (not creation or BA.UI.autoOpened) then BA.UI.Hide() end
    end
  end

  local sig = signature(ctx, BA.Current.build and BA.Current.build.id)
  if force or sig ~= lastSig then
    if sig ~= lastSig then
      fastUntil = Ext.Utils.MonotonicTime() + FAST_WINDOW_MS
      lastHighlight = -math.huge
    end
    lastSig = sig
    local okR, err = pcall(BA.UI.Render, ctx, ranked, idx, analysis or { checks = {}, warnings = {} })
    if not okR then Ext.Utils.PrintError("[Build Advisor] render failed: " .. tostring(err)) end
  end
end

local function onTick()
  local now = Ext.Utils.MonotonicTime()
  -- the advisor window steps aside while the game's pause menu is open (read in the deferred UI update)
  if now - lastMenu >= 100 then lastMenu = now; BA.HL.Run(BA.HL.CheckMenu) end
  pcall(BA.UI.SetMenuHidden, BA.HL.menuOpen == true)
  if now - lastDetect >= DETECT_INTERVAL_MS then
    lastDetect = now
    BA.Refresh(false)
    pcall(BA.UI.Watch)
  end
  local fast = now < fastUntil
  if BA.Settings.Highlight and now - lastHighlight >= (fast and FAST_HIGHLIGHT_MS or HIGHLIGHT_INTERVAL_MS) then
    lastHighlight = now
    local cur = BA.Current
    if cur and cur.analysis and BA.IsCreationMode(cur.ctx) then
      local opts = { onlyPlannedAbilities = cur.ctx.mode == "Level Up", addClass = cur.analysis.ringAddClass, fresh = fast }
      local a = cur.analysis
      BA.HL.Run(function()
        local ok, err = pcall(BA.HL.Apply, a.highlight, a.abilityPlan, a.skillPlan, opts)
        if not ok then Ext.Utils.PrintWarning("[Build Advisor] highlight failed: " .. tostring(err)) end
      end)
    end
  end
end

-- Alt, Ctrl, Shift or the Windows key is held: the combination belongs to the game or another mod. Modifiers prints
-- as "SDLKeyModifier(LAlt,Num)"; the lock keys in it do not count, nor does the pressed key itself: a hotkey set to
-- RCTRL names RCtrl in its own event.
local function modifierHeld(e)
  local own = tostring(e.Key):upper()
  for m in tostring(e.Modifiers):gmatch("%a+") do
    if m:upper() ~= own and (m:find("Alt", 1, true) or m:find("Ctrl", 1, true) or m:find("Shift", 1, true)
        or m:find("Gui", 1, true)) then return true end
  end
  return false
end

local function onKey(e)
  if e.Event == "KeyDown" and not e.Repeat and tostring(e.Key) == BA.Settings.Hotkey and not modifierHeld(e) then
    BA.UI.Toggle()
  end
end

local initialized = false
local function init()
  if initialized then return end
  BA.LoadSettings()
  BA.UI.Init()
  initialized = true
  Ext.Events.Tick:Subscribe(onTick)
  Ext.Events.KeyInput:Subscribe(onKey)
  Ext.Utils.Print("[Build Advisor] loaded - press " .. BA.Settings.Hotkey .. " to toggle the advisor.")
end

-- IMGUI is ready once the client has finished loading the session; also init on reset (console "reset").
Ext.Events.SessionLoaded:Subscribe(init)
Ext.Events.ResetCompleted:Subscribe(init)
-- Character creation at the main menu happens before SessionLoaded on some versions
Ext.Events.Tick:Subscribe(function() if not initialized then pcall(init) end end)

-- Console helpers:  !ba_dump   !ba_toggle   !ba_hotkey F7
Ext.RegisterConsoleCommand("ba_dump", function()
  local ok, ctx = pcall(BA.Detect)
  _D(ok and ctx or ("detect error: " .. tostring(ctx)))
  if BA.HL.ms then Ext.Utils.Print(string.format("[Build Advisor] last menu pass: %s ms, %s nodes, %s outlines", tostring(BA.HL.ms), tostring(BA.HL.nodes), tostring(BA.HL.outlines))) end
end)
Ext.RegisterConsoleCommand("ba_toggle", function() BA.UI.Toggle() end)
Ext.RegisterConsoleCommand("ba_hotkey", function(_, key)
  if key and key ~= "" then BA.Settings.Hotkey = key:upper(); BA.SaveSettings(); Ext.Utils.Print("[Build Advisor] hotkey = " .. BA.Settings.Hotkey) end
end)
