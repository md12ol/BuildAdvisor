-- Reads the character currently being created / respecced / levelled up (or the selected party member)
-- from ECS components. Everything is wrapped in pcall: component layouts change between game patches.

BA = BA or {}

local NULL_GUID = "00000000-0000-0000-0000-000000000000"
local ABILITIES = { "STR", "DEX", "CON", "INT", "WIS", "CHA" }
local ABILITY_IDS = { Strength = "STR", Dexterity = "DEX", Constitution = "CON", Intelligence = "INT", Wisdom = "WIS", Charisma = "CHA" }
BA.ABILITIES = ABILITIES

function BA.Norm(s)
  local r = tostring(s or ""):lower():gsub("[^%w]", "")
  return r
end

local function try(f, ...)
  local ok, r = pcall(f, ...)
  if ok then return r end
  return nil
end

local function validGuid(g)
  return g ~= nil and g ~= "" and g ~= NULL_GUID
end

local function translated(ts)
  if not ts then return nil end
  local s = try(function() return ts:Get() end)
  if (not s or s == "") then s = try(function() return Ext.Loca.GetTranslatedString(ts.Handle.Handle) end) end
  -- a mod's name can come with spaces around it
  s = s and s:match("^%s*(.-)%s*$")
  if s == "" then return nil end
  return s
end

-- Returns resource, display name, internal name
local cache = {}
local function resource(guid, kind)
  if not validGuid(guid) then return nil end
  local key = kind .. guid
  if cache[key] == nil then
    local res = try(Ext.StaticData.Get, guid, kind)
    if res then
      cache[key] = { res = res, display = translated(res.DisplayName), name = try(function() return res.Name end) }
    else
      cache[key] = false
    end
  end
  return cache[key] or nil
end

-- Base class name (English internal name, e.g. "Paladin") + subclass display name
local function classInfo(classGuid, subGuid)
  local c = resource(classGuid, "ClassDescription")
  if not c then return nil end
  local info = { name = c.name, display = c.display or c.name, sub = nil }
  -- If we were handed a subclass, walk to its parent
  local parent = try(function() return c.res.ParentGuid end)
  if validGuid(parent) then
    local p = resource(parent, "ClassDescription")
    if p then
      info.sub = c.display or c.name
      info.name, info.display = p.name, p.display or p.name
    end
  end
  local s = resource(subGuid, "ClassDescription")
  if s then info.sub = s.display or s.name end
  return info
end

-- pointBuy: character creation / respec definitions store the points bought on top of the base 8
-- (STR 15 reads back as 7). A real score is never below 8 there, so all-below-8 means offsets.
local function abilityTable(arr, pointBuy)
  if not arr then return nil end
  local n = try(function() return #arr end) or 0
  if n < 6 then return nil end
  local off = (n >= 7) and 1 or 0 -- index 1 is "None" in the 7-entry layout
  local t, max = {}, 0
  for i, a in ipairs(ABILITIES) do
    t[a] = try(function() return arr[i + off] end)
    if type(t[a]) == "number" and t[a] > max then max = t[a] end
  end
  if pointBuy and max < 8 then
    for _, a in ipairs(ABILITIES) do if type(t[a]) == "number" then t[a] = t[a] + 8 end end
  end
  return t
end

-- Racial +2/+1 choices from a LevelUpData (character creation only)
local function racialBonuses(levelUpData)
  local out = {}
  try(function()
    for _, sel in ipairs(levelUpData.Upgrades.AbilityBonuses) do
      for i, ab in ipairs(sel.Bonuses) do
        local short = ABILITY_IDS[tostring(ab)]
        local amt = sel.BonusAmounts and sel.BonusAmounts[i]
        if short and amt then out[short] = (out[short] or 0) + amt end
      end
    end
  end)
  return out
end

local function originName(originGuidOrName)
  if not originGuidOrName then return nil end
  local r = resource(originGuidOrName, "Origin")
  if r then return r.name end
  return tostring(originGuidOrName) -- Origin component already stores the name
end

local function raceInfo(raceGuid, subraceGuid)
  local r = resource(validGuid(subraceGuid) and subraceGuid or raceGuid, "Race")
  local base = resource(raceGuid, "Race")
  if not r and not base then return nil end
  return { display = (r and r.display) or (base and base.display), name = (r and r.name) or (base and base.name),
           baseDisplay = base and base.display }
end

local function displayName(e)
  return try(function() return translated(e.DisplayName.Name) end)
      or try(function() return e.DisplayName.NameKey and translated(e.DisplayName.NameKey) end)
end

local function classesOf(e)
  local list = {}
  try(function()
    for _, c in ipairs(e.Classes.Classes) do
      local ci = classInfo(c.ClassUUID, c.SubClassUUID)
      if ci then ci.level = c.Level; table.insert(list, ci) end
    end
  end)
  return list
end

local function uuidOf(ch)
  local u = ch and try(function() return ch.Uuid.EntityUuid end)
  return validGuid(u) and tostring(u):lower() or nil
end

-- Whether a character belongs to the player at this client: true, false, or nil when its owner cannot be read.
-- On a client the local player is always user 1. ClientControl does not tell: every player's controlled character
-- carries it on every client.
local LOCAL_USER = 1
local NO_USER = { [4294901760] = true, [-65536] = true } -- the game's null user id, unsigned and signed
local function isMine(ch)
  if not ch then return nil end
  local id = try(function() return ch.ClientCharacter.ReservedUserID end)
  if id == nil then id = try(function() return ch.UserReservedFor.UserID end) end
  id = tonumber(tostring(id))
  if id == nil or NO_USER[id] then return nil end
  return id == LOCAL_USER
end

-- The character this client controls
local function controlledCharacter()
  local list, unknown = {}, nil
  for _, ch in ipairs(try(Ext.Entity.GetAllEntitiesWithComponent, "ClientControl") or {}) do
    if try(function() return ch.Classes ~= nil end) then list[#list + 1] = ch end
  end
  for _, ch in ipairs(list) do
    local mine = isMine(ch)
    if mine then return ch end
    if mine == nil then unknown = unknown or ch end
  end
  return unknown or (#list == 1 and list[1]) or nil
end

-- In multiplayer every player's creation, respec and level-up definition reaches every client, in an order that
-- changes from one query to the next. This client shows only its own, found by two independent signs so that one
-- failing does not hide the window: the page open on this screen (BA.HL.screen: its kind, and for a level-up the
-- character it names), and the owner of the definition's character. One with an unreadable owner counts only while
-- such a page is open here, or when the pages cannot be read at all.
-- charOf(entity) gives the definition's character; fit(entity) how well it matches what is known of the own one.
-- Among several unowned ones (two players create or respec at once) the one that fits the open page and the
-- controlled character best wins; a better one takes over only after SWITCH_AFTER detections in a row, because the
-- page shows a new class before the definition does.
local SWITCH_AFTER = 3
local shown, better = {}, {} -- component -> tostring of the entity shown last; detections a better one has waited

local function bestFit(component, list, fit)
  local best, bestScore, last, lastScore
  for _, e in ipairs(list) do
    local score = fit(e)
    if best == nil or score > bestScore then best, bestScore = e, score end
    if tostring(e) == shown[component] then last, lastScore = e, score end
  end
  if last and bestScore > lastScore then
    better[component] = (better[component] or 0) + 1
    if better[component] < SWITCH_AFTER then return last end
  elseif last then
    best = last
  end
  better[component] = nil
  return best
end

local function ownEntity(component, kind, charOf, fit)
  local list = try(Ext.Entity.GetAllEntitiesWithComponent, component) or {}
  local screen = BA.HL.screen
  local pageOpen = screen and screen.kind == kind
  local pick, unknown = nil, {}
  if pageOpen and screen.uuid then
    for _, e in ipairs(list) do if uuidOf(charOf(e)) == screen.uuid then pick = e end end
  end
  for _, e in ipairs(pick and {} or list) do
    local mine = isMine(charOf(e))
    if mine then pick = pick or e end
    if mine == nil and (pageOpen or screen == nil) then unknown[#unknown + 1] = e end
  end
  pick = pick or bestFit(component, unknown, fit)
  shown[component] = pick and tostring(pick) or nil
  return pick
end

local function noCharacter() return nil end
local function levelUpCharacter(e) return try(function() return e.CCLevelUpDefinition.Character end) end

local function sameName(a, b) return a ~= nil and b ~= nil and BA.Norm(a) == BA.Norm(b) end

local function levelUpFit(e)
  local here = controlledCharacter()
  return here and sameName(displayName(levelUpCharacter(e)), displayName(here)) and 1 or 0
end

-- One point each for the class, race and origin selected on the open page and for the controlled character's name
local function definitionFit(component)
  return function(e)
    local def = try(function() return e[component].Definition end)
    local base = def and try(function() return def.Definition end)
    local data = def and try(function() return def.LevelUpData end)
    data = data and (try(function() return data[1] end) or data)
    local page, here, score = BA.HL.screen or {}, controlledCharacter(), 0
    local class = data and resource(try(function() return data.Class end), "ClassDescription")
    local race = base and resource(try(function() return base.Race end), "Race")
    if class and sameName(class.name, page.class) then score = score + 1 end
    if race and sameName(race.name, page.race) then score = score + 1 end
    if base and sameName(originName(try(function() return base.Origin end)), page.origin) then score = score + 1 end
    if def and here and sameName(try(function() return def.Name end), displayName(here)) then score = score + 1 end
    return score
  end
end

-- Character-creation style definition (new game or Withers respec)
local function fromCharacterDefinition(def, mode)
  local ctx = { mode = mode, level = 1, classes = {} }
  local base = def.Definition
  ctx.name = try(function() return def.Name end)
  ctx.race = raceInfo(try(function() return base.Race end), try(function() return base.Subrace end))
  ctx.origin = originName(try(function() return base.Origin end))
  local lud = try(function() return def.LevelUpData end)
  if lud then
    local ci = classInfo(lud.Class, lud.SubClass)
    if ci then ci.level = 1; ctx.classes = { ci }; ctx.pendingClass = ci end
    ctx.racial = racialBonuses(lud)
  end
  ctx.abilities = abilityTable(try(function() return def.Abilities end), true)
  return ctx
end

local DEFINITIONS = { "CCRespecDefinition", "CCFullRespecDefinition", "CCCharacterDefinition" }
local MODE = { CCRespecDefinition = "Respec", CCCharacterDefinition = "Character Creation" }

local function fromFullRespec(d)
  local c = { mode = "Respec", level = 1, classes = {} }
  c.name = d.Name
  c.race = raceInfo(d.Definition.Race, d.Definition.Subrace)
  c.origin = originName(d.Definition.Origin)
  local first = d.LevelUpData and d.LevelUpData[1]
  local ci = first and classInfo(first.Class, first.SubClass)
  if ci then ci.level = 1; c.classes = { ci }; c.pendingClass = ci end
  c.racial = first and racialBonuses(first)
  c.abilities = abilityTable(d.Abilities, true)
  return c
end

-- The own creation or respec of this component, or nil
local function fromDefinition(comp)
  local e = ownEntity(comp, "creation", noCharacter, definitionFit(comp))
  if not e then return nil end
  local ctx = try(function()
    if MODE[comp] then return fromCharacterDefinition(e[comp].Definition, MODE[comp]) end
    return fromFullRespec(e[comp].Definition)
  end)
  if ctx and ctx.mode == "Respec" then
    -- the definition does not say which character it is: the one this client controls, when name or origin fit
    local here = controlledCharacter()
    local origin = here and originName(try(function() return here.Origin.Origin end))
    if here and (sameName(displayName(here), ctx.name)
        or (sameName(origin, ctx.origin) and BA.Norm(origin) ~= "generic")) then ctx.uuid = uuidOf(here) end
  end
  return ctx
end

function BA.Detect()
  -- 1) Level up
  local e = ownEntity("CCLevelUpDefinition", "levelup", levelUpCharacter, levelUpFit)
  if e then
    local ctx = try(function()
      local lu = e.CCLevelUpDefinition
      local ch = lu.Character
      local c = { mode = "Level Up", classes = ch and classesOf(ch) or {} }
      c.level = ((ch and try(function() return ch.EocLevel.Level end)) or 0) + 1
      c.name = ch and displayName(ch)
      c.uuid = uuidOf(ch)
      c.origin = ch and originName(try(function() return ch.Origin.Origin end))
      c.race = ch and raceInfo(try(function() return ch.Race.Race end))
      local lud = lu.LevelUp.LevelUpData
      c.pendingClass = classInfo(lud.Class, lud.SubClass)
      return c
    end)
    if ctx then return ctx end
  end

  -- 2) Withers respec or new game character creation, the component of the open page first
  local first = BA.HL.screen and BA.HL.screen.component
  local ctx = first and fromDefinition(first)
  for _, comp in ipairs(ctx and {} or DEFINITIONS) do
    ctx = comp ~= first and fromDefinition(comp) or nil
    if ctx then break end
  end
  if ctx then return ctx end

  -- 3) Not in a creation screen: the party member this client controls
  local ch = controlledCharacter()
  if not ch then return nil end
  ctx = { mode = "Party", classes = classesOf(ch), uuid = uuidOf(ch) }
  ctx.level = try(function() return ch.EocLevel.Level end) or 1
  ctx.name = displayName(ch)
  ctx.origin = originName(try(function() return ch.Origin.Origin end))
  ctx.race = raceInfo(try(function() return ch.Race.Race end))
  ctx.abilities = abilityTable(try(function() return ch.Stats.Abilities end))
  ctx.abilitiesAreFinal = true
  return ctx
end

-- Mode in which the in-menu highlighter should run
function BA.IsCreationMode(ctx)
  return ctx ~= nil and ctx.mode ~= "Party"
end
