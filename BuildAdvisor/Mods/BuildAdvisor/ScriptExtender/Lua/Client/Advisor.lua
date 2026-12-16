-- Pure logic: pick builds for a character and work out what to choose right now.

BA = BA or {}

local function classCounts(classes)
  local t = {}
  for _, c in ipairs(classes or {}) do t[c.name] = (t[c.name] or 0) + (c.level or 0) end
  return t
end

local function planCounts(build, upto)
  local t = {}
  for i = 1, math.min(upto, #build.levels) do
    local cls = build.levels[i].cls
    t[cls] = (t[cls] or 0) + 1
  end
  return t
end

function BA.OriginKey(ctx)
  return ctx and BA.Norm(ctx.origin) or ""
end

function BA.OriginInfo(ctx)
  return BA.Origins[BA.OriginKey(ctx)]
end

-- the game's origin resource names are ids ("DarkUrge", "Laezel"): show the names players know
local ORIGIN_NAME = { darkurge = "The Dark Urge", laezel = "Lae'zel" }
function BA.OriginLabel(o)
  return ORIGIN_NAME[BA.Norm(o)] or (tostring(o):gsub("(%l)(%u)", "%1 %2"))
end

-- Origin characters keep their race; a custom Tav and the Dark Urge choose it
function BA.RaceLocked(ctx)
  local key = BA.OriginKey(ctx)
  return BA.OriginInfo(ctx) ~= nil and key ~= "generic" and key ~= "darkurge"
end

-- The class that was (or is being) taken at level 1
local function startClass(ctx)
  if ctx.mode ~= "Level Up" and ctx.pendingClass then return ctx.pendingClass.name end
  local first = ctx.classes and ctx.classes[1]
  return first and first.name or (ctx.pendingClass and ctx.pendingClass.name)
end

-- The classes the builds use
local buildClasses = {}
for _, b in ipairs(BA.Builds) do
  for _, c in ipairs(b.classes) do buildClasses[c] = true end
end

-- The name a class goes by in the window: the builds' own, or for a class added by another mod its display name
local function classLabel(c)
  return not buildClasses[c.name] and c.display or tostring(c.name)
end

-- The first class the character has that no build uses (a class added by another mod), or nil. During creation and
-- respec that is the class picked on the screen; a level-up only looking at such a class does not count.
function BA.UnusedClass(ctx)
  for _, c in ipairs(ctx and ctx.classes or {}) do
    if not buildClasses[c.name] then return c end
  end
  return nil
end

-- Returns ordered list of { build = b, reason = "..." }. For a character with a class no build uses it opens with
-- { none = <that class> }: nothing is recommended, every build can still be picked by hand.
function BA.RankBuilds(ctx, showAll)
  local out, seen = {}, {}
  local function add(b, reason)
    if b and not seen[b.id] then seen[b.id] = true; table.insert(out, { build = b, reason = reason }) end
  end

  local unused = BA.UnusedClass(ctx)
  if unused then
    out[1] = { none = unused }
    for _, b in ipairs(BA.Builds) do add(b, "Tier " .. b.tier) end
    return out
  end

  local origin = BA.OriginInfo(ctx)
  if origin then
    for _, id in ipairs(origin.builds) do add(BA.BuildById[id], "Best for " .. BA.OriginLabel(ctx.origin)) end
  end

  local start = ctx and startClass(ctx)
  local have = classCounts(ctx and ctx.classes)
  if start then
    for _, b in ipairs(BA.Builds) do
      if b.start == start then add(b, "Starts as " .. start) end
    end
    for _, b in ipairs(BA.Builds) do
      for _, c in ipairs(b.classes) do
        if c == start then add(b, "Uses " .. start) end
      end
    end
  end
  -- multiclassed characters: also builds that contain every class they already have
  for _, b in ipairs(BA.Builds) do
    local ok = next(have) ~= nil
    for cls in pairs(have) do
      local found = false
      for _, c in ipairs(b.classes) do if c == cls then found = true end end
      ok = ok and found
    end
    if ok then add(b, "Matches your classes") end
  end
  if showAll or #out == 0 then
    for _, b in ipairs(BA.Builds) do add(b, "Tier " .. b.tier) end
  end
  return out
end

-- Everything the UI needs for the current step
function BA.Analyse(ctx, build)
  local a = { checks = {}, warnings = {} }
  local n = math.max(1, math.min(ctx.level or 1, #build.levels))
  a.level = n
  a.step = build.levels[n]
  a.nextStep = (ctx.mode == "Party") and build.levels[n + 1] or nil

  -- Race (only relevant during creation / respec; origins are locked)
  if ctx.race and (ctx.mode == "Character Creation" or ctx.mode == "Respec") then
    local rn = BA.Norm(ctx.race.display)
    local best, alt = BA.Norm(build.races[1]), false
    for i = 2, #build.races do if rn == BA.Norm(build.races[i]) then alt = true end end
    -- label: the short name the window lists among the matching choices; locked: nothing to choose
    if BA.RaceLocked(ctx) then
      table.insert(a.checks, { ok = true, locked = true, label = "race",
                               text = "Race: " .. tostring(ctx.race.display) .. " (locked for this origin)" })
    elseif rn == best or rn:find(best, 1, true) then
      table.insert(a.checks, { ok = true, label = "race", text = "Race: " .. ctx.race.display .. " - best pick" })
    elseif alt then
      table.insert(a.checks, { ok = true, label = "race (an alternative)",
                               text = "Race: " .. ctx.race.display .. " - good alternative (best: " .. build.races[1] .. ")" })
    else
      table.insert(a.checks, { ok = false, label = "race",
                               text = "Race: " .. tostring(ctx.race.display) .. " -> pick " .. table.concat(build.races, " / ") })
    end
  end

  -- Class for this level
  local want = a.step.cls
  if ctx.mode == "Party" then
    want = a.nextStep and a.nextStep.cls
  end
  if ctx.pendingClass and ctx.mode ~= "Party" then
    local ok = ctx.pendingClass.name == want
    table.insert(a.checks, { ok = ok, label = "class", text = ok and ("Class this level: " .. want) or
      ("Class this level: " .. classLabel(ctx.pendingClass) .. " -> take " .. want) })
  end

  -- Class split so far vs plan
  local have = classCounts(ctx.classes)

  -- A level in a class the character does not have yet starts at the level-up screen's Add Class button; one in
  -- another class it has is picked with the class arrows. The button is ringed until the player is choosing among
  -- the new classes (the pending class is then one the character does not have).
  if ctx.mode == "Level Up" and want then
    if not have[want] then
      a.classMove = "add"
      a.ringAddClass = not (ctx.pendingClass and not have[ctx.pendingClass.name])
    elseif ctx.pendingClass and ctx.pendingClass.name ~= want then
      a.classMove = "switch"
    end
  end
  local expect = planCounts(build, (ctx.mode == "Level Up") and n - 1 or n)
  if ctx.mode ~= "Character Creation" and ctx.mode ~= "Respec" then
    local diff, label = {}, {}
    for _, c in ipairs(ctx.classes or {}) do label[c.name] = classLabel(c) end
    for cls, lv in pairs(expect) do if (have[cls] or 0) ~= lv then table.insert(diff, cls .. " " .. (have[cls] or 0) .. "/" .. lv) end end
    for cls, lv in pairs(have) do if not expect[cls] then table.insert(diff, label[cls] .. " " .. lv .. "/0") end end
    if #diff > 0 then
      table.insert(a.warnings, "Class levels differ from the plan (" .. table.concat(diff, ", ") ..
        "). Keep following the plan or respec with Withers (100 gold) to line up.")
    end
  end

  -- Abilities
  if ctx.mode == "Character Creation" or ctx.mode == "Respec" then
    -- per-ability plan for the game's own point-buy rows: final score after the racial bonus, and that bonus
    a.skillPlan = build.skills
    a.abilityPlan = {}
    for _, ab in ipairs(BA.ABILITIES) do
      if build.base[ab] then
        local bonus = (ab == build.plus2 and 2) or (ab == build.plus1 and 1) or 0
        a.abilityPlan[ab] = { final = build.base[ab] + bonus, bonus = bonus }
      end
    end
  elseif ctx.mode == "Level Up" and a.step and a.step.asi then
    -- Ability Improvement / feat ability rows: the planned score after this level's raise, and the raise
    local scores = BA.PlannedScores(build, n)
    a.abilityPlan = {}
    for ab, amount in pairs(a.step.asi) do a.abilityPlan[ab] = { final = scores[ab], bonus = amount } end
  end
  if ctx.abilities then
    -- no racial choices read means the placement is unknown, not that no bonus was placed
    local racialKnown = ctx.racial ~= nil and next(ctx.racial) ~= nil
    for _, ab in ipairs(BA.ABILITIES) do
      local target = build.base[ab]
      local bonus = (ab == build.plus2 and 2) or (ab == build.plus1 and 1) or 0
      local cur = ctx.abilities[ab]
      if cur and target then
        if ctx.abilitiesAreFinal then
          table.insert(a.checks, { ok = cur >= target + bonus, label = ab, text = string.format("%s %d (plan >= %d)", ab, cur, target + bonus), minor = true })
        else
          local curBonus = (ctx.racial and ctx.racial[ab]) or 0
          local ok, text
          if racialKnown then
            ok = cur + curBonus == target + bonus
          else
            ok = cur == target or cur + curBonus == target + bonus
          end
          if cur == target and not ok then
            text = string.format("%s: racial bonus +%d -> make it +%d", ab, curBonus, bonus)
          else
            text = string.format("%s: %d -> set %d%s", ab, cur, target, bonus > 0 and (" (+" .. bonus .. " racial)") or "")
          end
          table.insert(a.checks, { ok = ok, minor = true, label = ab, text = text })
        end
      end
    end
  end

  -- Strings to highlight inside the game's own menus
  local hl = {}
  local function addHl(s) if s and s ~= "" then hl[BA.Norm(s)] = s end end
  local step = (ctx.mode == "Party") and a.nextStep or a.step
  if step then
    for _, s in ipairs(step.hl) do addHl(s) end
    addHl(step.cls)
    if step.swap then addHl(step.swap.out); addHl(step.swap.into) end
  end
  if ctx.mode == "Character Creation" or ctx.mode == "Respec" then
    addHl(build.races[1])
    addHl(build.start)
    addHl(build.bg)
    addHl(build.deity)
    for _, s in ipairs(build.skills or {}) do addHl(s) end
    for _, s in ipairs(build.raceHl or {}) do addHl(s) end
  elseif step and step.cls == "Cleric" and build.deity then
    addHl(build.deity) -- a first Cleric level taken at level-up also asks for a deity
  end
  -- every level-up of a prepared caster shows Prepare Spells again: ring what the plan prepared at earlier levels too
  if ctx.mode == "Level Up" then
    for i = 1, n - 1 do
      for _, s in ipairs(BA.PreparedPicks(build.levels[i])) do addHl(s) end
    end
  end
  a.highlight = hl
  return a
end

-- The menu labels of a level's "Prepare: A, B (note)" line, taken from its star list so the spelling matches the menu
function BA.PreparedPicks(step)
  local want = {}
  for _, line in ipairs(step and step.picks or {}) do
    local list = tostring(line):match("^Prepare:%s*(.*)$")
    if list then
      for name in list:gsub("%b()", ""):gmatch("[^,]+") do want[BA.Norm(name)] = true end
    end
  end
  local out = {}
  for _, s in ipairs(step and step.hl or {}) do
    if want[BA.Norm(s)] then out[#out + 1] = s end
  end
  return out
end

-- Planned ability scores after character level n: point buy + racial bonus + every planned raise up to n
function BA.PlannedScores(build, n)
  local s = {}
  for _, ab in ipairs(BA.ABILITIES) do
    s[ab] = (build.base[ab] or 8) + ((ab == build.plus2 and 2) or (ab == build.plus1 and 1) or 0)
  end
  for i = 1, math.min(n, #build.levels) do
    for ab, amount in pairs(build.levels[i].asi or {}) do s[ab] = s[ab] + amount end
  end
  return s
end
