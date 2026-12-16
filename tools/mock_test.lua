-- Offline test: mocks the Script Extender API and runs the mod through
-- character creation, level up, respec, party view and the in-menu highlighter (stars, rainbow outlines of tiles
-- and spell icons, point-buy and ability-improvement targets, feat sub-choices, spell swaps, restore on close).
local ROOT = ...
local LUA = ROOT .. "/BuildAdvisor/Mods/BuildAdvisor/ScriptExtender/Lua/"
-- Loot Advisor's mod Lua (the sibling checkout) for the gear test; tools/run_tests.py fills it in
local LA_LUA = nil

------------------------------------------------------------------ mock static data
local function ts(s) return { Get = function() return s end, Handle = { Handle = s } } end
local static = {
  ClassDescription = {
    pal = { Name = "Paladin", DisplayName = ts("Paladin") },
    sor = { Name = "Sorcerer", DisplayName = ts("Sorcerer") },
    clr = { Name = "Cleric", DisplayName = ts("Cleric") },
    rog = { Name = "Rogue", DisplayName = ts("Rogue") },
    ven = { Name = "Vengeance", DisplayName = ts("Oath of Vengeance"), ParentGuid = "pal" },
    wiz = { Name = "Wizard", DisplayName = ts("Wizard") },
    evo = { Name = "EvocationSchool", DisplayName = ts("Evocation"), ParentGuid = "wiz" },
    stm = { Name = "StormSorcery", DisplayName = ts("Storm Sorcery"), ParentGuid = "sor" },
  },
  Race = { horc = { Name = "HalfOrc", DisplayName = ts("Half-Orc") }, human = { Name = "Human", DisplayName = ts("Human") },
           helf = { Name = "HighElf", DisplayName = ts("High Elf") } },
  Origin = { tav = { Name = "Generic" }, sh = { Name = "ShadowHeart" } },
}

------------------------------------------------------------------ mock IMGUI
local log = {}
local function node(kind, label)
  local n = { kind = kind, Label = label, children = {} }
  local mt = {}
  mt.__index = function(t, k)
    if k:sub(1, 3) == "Add" then
      return function(self, l)
        local c = node(k:sub(4), l)
        table.insert(self.children, c)
        if k == "AddText" or k == "AddBulletText" or k == "AddSeparatorText" then table.insert(log, k:sub(4) .. ": " .. tostring(l)) end
        return c
      end
    end
    return function() end
  end
  return setmetatable(n, mt)
end

------------------------------------------------------------------ mock Noesis tree
local function nel(text, kids)
  local e = { Text = text, kids = kids or {}, VisualChildrenCount = #(kids or {}) }
  function e:VisualChild(i) return self.kids[i] end
  return e
end
local uiRoot = nel(nil, {
  nel("Half-Orc"), nel("Human"), nel(nil, { nel("Paladin"), nel("Sorcerer"), nel("Oath of Vengeance") }),
  nel("Athletics"), nel("Stealth"), nel("Great Weapon Master"),
})
-- list item whose label TextBlock is bound (Text reads nil); the name lives on the DataContext
local boundTB = nel("[ForceUpdate]")
local item = nel(nil, { nel(nil, { boundTB }) })
item.Type = "ListBoxItem"; item.DataContext = { Name = "hdeadbeefg1234g", IDString = "Intimidation" }
table.insert(uiRoot.kids, item); uiRoot.VisualChildrenCount = #uiRoot.kids
-- point-buy row (ls.VMAbility DataContext) with its name and value TextBlocks
local strName, strVal = nel("Strength"), nel("17")
local strBtn = nel(nil); strBtn.Type = "ls.LSRepeatButton"
local strRow = nel(nil, { nel(nil, { strName, strVal, strBtn }) })
strRow.Type = "ContentPresenter"; strRow.DataContext = { Type = "ls.VMAbility", Ability = "Strength", BaseValue = 15 }
local dexName = nel("Dexterity")
local dexBtn = nel(nil); dexBtn.Type = "ls.LSRepeatButton"
local dexRow = nel(nil, { dexName, nel("12"), dexBtn })
-- summary panel row: same view model, abbreviated label -> must stay untouched
local sumName = nel("STR") -- the summary panel abbreviates
local sumRow = nel(nil, { sumName }); sumRow.Type = "ContentPresenter"
sumRow.DataContext = { Type = "ls.VMAbility", Ability = "Strength", BaseValue = 15 }
table.insert(uiRoot.kids, sumRow)
-- skill proficiency summary + its Change button
local skillSummary, changeBtn = nel("Religion, Insight, Intimidation"), nel("Change")
table.insert(uiRoot.kids, skillSummary); table.insert(uiRoot.kids, changeBtn)
-- skill picker row: name and value TextBlocks are both bound; only the name may be marked
local pickName, pickValue = nel("[ForceUpdate]"), nel("[ForceUpdate]")
local pickIcon = nel(nil); pickIcon.Type = "Image"
local pickGrid = nel(nil, { pickName }); pickGrid.Type = "Grid"
-- value column row: same view model, no icon
local valRow = nel(nil, { pickValue }); valRow.Type = "ContentPresenter"
valRow.DataContext = { Type = "ls.VMCharacterCreationSkill", Skill = "Athletics" }
table.insert(uiRoot.kids, valRow)
local pickRow = nel(nil, { pickIcon, pickGrid }); pickRow.Type = "ContentPresenter"
pickRow.DataContext = { Type = "ls.VMCharacterCreationSkill", Skill = "Athletics" }
table.insert(uiRoot.kids, pickRow)
dexRow.Type = "ContentPresenter"; dexRow.DataContext = { Type = "ls.VMAbility", Ability = "Dexterity", BaseValue = 12 }
table.insert(uiRoot.kids, strRow); table.insert(uiRoot.kids, dexRow); uiRoot.VisualChildrenCount = #uiRoot.kids

------------------------------------------------------------------ mock entities
local entities = {}
local subs = { Tick = {}, KeyInput = {}, SessionLoaded = {}, ResetCompleted = {} }
local function event(name) return { Subscribe = function(_, f) table.insert(subs[name], f) end } end
local now = 0
local files = {}
local deferred = {}

Ext = {
  Require = function(p) return dofile(LUA .. p) end,
  StaticData = { Get = function(g, kind) return static[kind] and static[kind][g] end },
  Loca = { GetTranslatedString = function(h) return h == "hdeadbeefg1234g" and "Intimidation" or h end },
  Entity = { GetAllEntitiesWithComponent = function(c) return entities[c] or {} end },
  IMGUI = { NewWindow = function(t) return node("Window", t) end },
  UI = { GetRoot = function() return uiRoot end, Instantiate = function() return {} end,
         Defer = function(f) table.insert(deferred, f) end }, -- run at the end of tick(), like the next UI update
  IO = { LoadFile = function(p) return files[p] end, SaveFile = function(p, s) files[p] = s; return true end },
  Json = { Parse = function() return {} end, Stringify = function() return "{}" end },
  Utils = { MonotonicTime = function() return now end, Print = print, PrintWarning = print, PrintError = print },
  Events = { Tick = event("Tick"), KeyInput = event("KeyInput"), SessionLoaded = event("SessionLoaded"), ResetCompleted = event("ResetCompleted") },
}
Ext.RegisterConsoleCommand = function() end
_D = print

dofile(LUA .. "BootstrapClient.lua")
for _, f in ipairs(subs.SessionLoaded) do f() end

local function tick()
  now = now + 1100
  for _, f in ipairs(subs.Tick) do f() end
  local q = deferred; deferred = {}
  for _, f in ipairs(q) do f() end
end
local function dump(title)
  print("\n==== " .. title .. " ====")
  for _, l in ipairs(log) do print(l) end
  log = {}
end
local fails = 0
local function expect(cond, msg) if not cond then fails = fails + 1; print("FAIL: " .. msg) else print("ok: " .. msg) end end

-- 1) New game: Tav, Human Paladin, wrong abilities
local abil = { 0, 10, 10, 10, 10, 10, 10 }
entities.CCCharacterDefinition = { {
  CCCharacterDefinition = { Definition = {
    Name = "Tav", Abilities = abil,
    Definition = { Race = "human", Subrace = "", Origin = "tav" },
    LevelUpData = { Class = "pal", SubClass = "", Upgrades = { AbilityBonuses = {} } },
  } } } }
tick(); dump("Character creation: Human Paladin")
expect(BA.Current.build.id == "sorcadin", "Paladin start recommends Sorcadin first")
expect(BA.UI.window.Open == true, "window auto-opened")
expect(uiRoot.kids[1].Text == "* Half-Orc", "Half-Orc highlighted in menu")
expect(uiRoot.kids[2].Text == "Human", "Human not highlighted")
expect(uiRoot.kids[3].kids[1].Text == "* Paladin", "Paladin highlighted")
expect(uiRoot.kids[3].kids[3].Text == "* Oath of Vengeance", "Oath of Vengeance highlighted")
expect(uiRoot.kids[4].Text == "* Athletics", "Athletics highlighted")
expect(boundTB.Text == "* Intimidation", "bound list-item label highlighted via DataContext")
expect(strName.Text == "Strength (17, +2)", "point-buy row shows target and racial bonus: " .. tostring(strName.Text))
expect(dexName.Text == "Dexterity (10)", "point-buy row shows target without bonus: " .. tostring(dexName.Text))
expect(strVal.Text == "17", "point-buy value untouched")
expect(sumName.Text == "STR", "summary panel STR label untouched")
expect(changeBtn.Text == "* Change", "skill Change button marked when a planned skill is missing")
expect(pickName.Text == "* Athletics" and pickValue.Text == "[ForceUpdate]", "skill picker marks the name only")
skillSummary.Text = "Athletics, Intimidation, Persuasion, Insight, Religion"
tick()
expect(changeBtn.Text == "Change", "skill Change button unmarked once skills match")

-- real layout: VMSkill items (IsProficient) followed by an ls.LSToggleButton with a bound label
for i = #uiRoot.kids, 1, -1 do if uiRoot.kids[i] == skillSummary or uiRoot.kids[i] == changeBtn then table.remove(uiRoot.kids, i) end end
local function skillVM(name, prof) local e = nel(nil, { nel("[ForceUpdate]") }); e.Type = "ContentPresenter"; e.DataContext = { Type = "ls.VMSkill", Skill = name, IsProficient = prof }; return e end
local toggleLabel = nel("[ForceUpdate]")
local toggle = nel(nil, { nel(nil, { toggleLabel }) }); toggle.Type = "ls.LSToggleButton"; toggle.kids[1].Type = "Grid"
local box = nel(nil, { skillVM("Athletics", true), skillVM("Intimidation", true), skillVM("Persuasion", false), skillVM("Insight", true), toggle }); box.Type = "StackPanel"
table.insert(uiRoot.kids, box); uiRoot.VisualChildrenCount = #uiRoot.kids
tick()
expect(toggleLabel.Text == "* Change", "Change toggle marked from VMSkill proficiencies: " .. tostring(toggleLabel.Text))
box.kids[3].DataContext.IsProficient = true
tick()
expect(toggleLabel.Text == "Change", "Change toggle unmarked once VMSkill has every planned skill")
local bad = 0
for _, c in ipairs(BA.Current.analysis.checks) do if not c.ok then bad = bad + 1 end end
expect(bad >= 2, "race + abilities flagged as CHANGE")

-- 2) Fix race and abilities -> checks pass
entities.CCCharacterDefinition[1].CCCharacterDefinition.Definition.Definition.Race = "horc"
local d = entities.CCCharacterDefinition[1].CCCharacterDefinition.Definition
d.Abilities = { 0, 7, 2, 6, 0, 0, 7 } -- the game stores points bought above the base 8
d.LevelUpData.Upgrades.AbilityBonuses = { { Bonuses = { "Strength", "Charisma" }, BonusAmounts = { 2, 1 } } }
tick(); dump("Character creation: fixed")
local allOk = true
for _, c in ipairs(BA.Current.analysis.checks) do if not c.ok then allOk = false; print("  not ok: " .. c.text) end end
expect(allOk, "all checks OK after following advice")
entities.CCCharacterDefinition = nil

-- 3) Level up to level 7 (Paladin 6 -> should take Sorcerer)
local char = { EocLevel = { Level = 6 }, Classes = { Classes = { { ClassUUID = "pal", SubClassUUID = "ven", Level = 6 } } },
               Origin = { Origin = "Generic" }, Race = { Race = "horc" }, DisplayName = { Name = ts("Tav") } }
entities.CCLevelUpDefinition = { { CCLevelUpDefinition = { Character = char, LevelUp = { LevelUpData = { Class = "pal", SubClass = "" } } } } }
uiRoot.kids[3].kids[2].Text = "Sorcerer"
tick(); dump("Level up 6 -> 7, picked Paladin")
expect(BA.Current.analysis.step.cls == "Sorcerer", "level 7 step is Sorcerer")
expect(uiRoot.kids[3].kids[2].Text == "* Sorcerer", "Sorcerer highlighted at level 7")
expect(uiRoot.kids[1].Text == "Half-Orc", "Half-Orc highlight restored after leaving CC")
expect(uiRoot.kids[3].kids[1].Text == "Paladin", "Paladin highlight removed")
expect(boundTB.Text == "Intimidation", "bound list-item label restored")
expect(strName.Text == "Strength" and dexName.Text == "Dexterity", "point-buy names restored after leaving CC")
entities.CCLevelUpDefinition = nil

-- 4) Origin: Shadowheart respec
entities.CCRespecDefinition = { { CCRespecDefinition = { Definition = {
  Name = "Shadowheart", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
  Definition = { Race = "helf", Subrace = "", Origin = "sh" },
  LevelUpData = { Class = "clr", SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
tick(); dump("Withers respec: Shadowheart")
expect(BA.Current.build.id == "lightquick", "Shadowheart -> Light Cleric / Sorcerer (lightquick first)")
entities.CCRespecDefinition = nil

-- 5) Party view (Astarion, rogue 3)
entities.ClientControl = { { EocLevel = { Level = 3 }, Classes = { Classes = { { ClassUUID = "rog", SubClassUUID = "", Level = 3 } } },
  Origin = { Origin = "Astarion" }, Race = { Race = "helf" }, DisplayName = { Name = ts("Astarion") }, Stats = { Abilities = { 0, 8, 17, 14, 13, 13, 10 } } } }
tick(); dump("Party: Astarion")
expect(BA.Current.build.id == "thx", "Astarion -> Gloom Stalker Thief hand crossbows (thx)")
expect(#BA.Current.analysis.warnings == 1, "class split warning (Rogue 3 vs Ranger 3)")
expect(BA.UI.window.Open == false, "window auto-hides when the selection screen closes")

-- 6) Hotkey toggles (unchanged by auto show / hide)
local function hotkey() for _, f in ipairs(subs.KeyInput) do f({ Event = "KeyDown", Key = "F7", Repeat = false }) end end
hotkey(); expect(BA.UI.window.Open == true, "F7 opens window in party view")
tick(); expect(BA.UI.window.Open == true, "party view does not auto-hide an F7-opened window")
hotkey(); expect(BA.UI.window.Open == false, "F7 closes window")

------------------------------------------------------------------ new highlight targets (outlines, rows, swaps)
-- element with an x:Name, Noesis properties (GetProperty / SetProperty) and children
local function pel(ty, name, kids, props)
  local e = nel(nil, kids)
  e.Type, e.Name, e.props = ty, name, props or {}
  function e:GetProperty(k) return self.props[k] end
  function e:SetProperty(k, v) self.props[k] = v end
  return e
end
local RING, ICON, CLEAR = { brush = "ring" }, { brush = "icon" }, { brush = "clear" }
local assets = pel("ui::UIWidget", "BuildAdvisorRes", { pel("Grid", "BA_Holder", {
  pel("Rectangle", "BA_TileRing", nil, { Fill = RING }), pel("Rectangle", "BA_IconRing", nil, { Fill = ICON }),
  pel("Rectangle", "BA_Clear", nil, { Fill = CLEAR }) }) })
-- a tile of the race / class / background / deity grids (CustomIconTemplate / ClassIconTemplate)
local function tile(vm)
  local label = nel("[ForceUpdate]")
  local grid = pel("Grid", nil, { pel("Rectangle", "icon"), pel("ls.LSNineSliceImage", "frame") })
  local panel = nel(nil, { grid, label }); panel.Type = "StackPanel"
  local cp = nel(nil, { panel }); cp.Type = "ContentPresenter"; cp.DataContext = vm
  local item = nel(nil, { cp }); item.Type = "ListBoxItem"; item.DataContext = vm
  return item, label, grid
end
-- a spell / cantrip icon (SpellIconTemplate: Border "border" with the spell's view model, 4 px BorderBrush)
local function spellIcon(name)
  local b = pel("Border", "border", { pel("Grid", "base", { pel("Rectangle"), nel("III") }) }, { BorderBrush = CLEAR })
  b.DataContext = { Type = "ls.VMCharacterCreationSpell", Name = name }
  return b
end
-- a passive / feat-choice row (SelectableEnhancement: check box images, name TextBlock, collapsed source TextBlock)
local function passiveRow(name)
  local txt, src = nel("[ForceUpdate]"), nel("")
  local img = nel(nil); img.Type = "Image"
  local grid = nel(nil, { img, txt, src }); grid.Type = "Grid"
  local cp = nel(nil, { grid }); cp.Type = "ContentPresenter"
  cp.DataContext = { Type = "ls.VMCharacterCreationPassive", Name = name }
  return cp, txt, src
end
-- an ability row with - / + buttons (point buy, Ability Improvement and feat ability choices)
local function abilityRow(ability)
  local name = nel("[ForceUpdate]")
  local ctl = nel(nil, { name }); ctl.Type = "Control"
  local minus, plus = nel(nil), nel(nil); minus.Type = "ls.LSButton"; plus.Type = "ls.LSButton"
  local panel = nel(nil, { ctl, minus, nel("14"), plus }); panel.Type = "StackPanel"
  local row = nel(nil, { panel }); row.Type = "ContentPresenter"
  row.DataContext = { Type = "ls.VMAbility", Ability = ability, BaseValue = 14 }
  return row, name
end
local function setRoot(kids) uiRoot = nel(nil, kids); uiRoot.Type = "ls.UICanvas" end

entities.ClientControl = nil
BA.HL.Clear()

-- 8) Character creation: Tav Cleric -> Light Cleric. Background grid + deity grid tiles are starred and outlined.
local soldierItem, soldierLabel, soldierGrid = tile({ Type = "ls.VMSelectable", Name = "Soldier" })
local acolyteItem, acolyteLabel, acolyteGrid = tile({ Type = "ls.VMSelectable", Name = "h0ac01e7eg0001g" })
local lathItem, lathLabel, lathGrid = tile({ Type = "ls.VMSelectable", Name = "Lathander" })
local lightTile, lightTileLabel, lightTileGrid = tile({ Type = "ls.VMSelectableClass", Name = "Light Domain", ShortName = "Light" })
local guidance = spellIcon("Guidance")
setRoot({ assets, soldierItem, acolyteItem, lathItem, lightTile, guidance, nel("Shield"), nel("Shield of Faith") })
local origLoca = Ext.Loca.GetTranslatedString
Ext.Loca.GetTranslatedString = function(h) if h == "h0ac01e7eg0001g" then return "Acolyte" end return origLoca(h) end
entities.CCCharacterDefinition = { {
  CCCharacterDefinition = { Definition = {
    Name = "Tav", Abilities = { 0, 0, 6, 7, 0, 7, 2 },
    Definition = { Race = "helf", Subrace = "", Origin = "tav" },
    LevelUpData = { Class = "clr", SubClass = "", Upgrades = { AbilityBonuses = {} } },
  } } } }
tick(); dump("Character creation: Tav Cleric")
expect(BA.Current.build.id == "lightquick", "Cleric start recommends the Light Cleric / Sorcerer build first")
expect(acolyteLabel.Text == "* Acolyte", "background tile starred via its loca handle: " .. tostring(acolyteLabel.Text))
expect(acolyteGrid.props.Background == RING, "background tile outlined with the rainbow ring")
expect(soldierLabel.Text == "[ForceUpdate]" and soldierGrid.props.Background == nil, "other background tile untouched")
expect(lathLabel.Text == "* Lathander" and lathGrid.props.Background == RING, "deity tile starred and outlined")
expect(lightTileLabel.Text == "* Light" and lightTileGrid.props.Background == RING, "subclass tile starred with its short name")
expect(guidance.props.BorderBrush == ICON, "planned cantrip icon outlined")
expect(uiRoot.kids[7].Text == "Shield" and uiRoot.kids[8].Text == "* Shield of Faith", "exact labels: Shield of Faith starred, Shield not")
-- leaving the screen restores everything
entities.CCCharacterDefinition = nil
tick()
expect(acolyteLabel.Text ~= "* Acolyte" and acolyteGrid.props.Background == CLEAR, "background tile restored on leaving")
expect(guidance.props.BorderBrush == CLEAR, "spell icon border restored on leaving")
expect(lathGrid.props.Background == CLEAR, "deity tile restored")
Ext.Loca.GetTranslatedString = origLoca

-- 9) Level up Gale 5 -> 6 (tempestevoker: Cleric 1). "Light" is wanted as a cantrip but must not star the Light
--    Domain tile; Tempest Domain is starred with its short name; the deity tile appears for the first Cleric level.
local tempTile, tempLabel, tempGrid = tile({ Type = "ls.VMSelectableClass", Name = "Tempest Domain", ShortName = "Tempest" })
local lightT, lightLabel, lightGrid = tile({ Type = "ls.VMSelectableClass", Name = "Light Domain", ShortName = "Light" })
local talos, talosLabel = tile({ Type = "ls.VMSelectable", Name = "Talos" })
local lightIcon, resistIcon, sacredIcon = spellIcon("Light"), spellIcon("Resistance"), spellIcon("Sacred Flame")
setRoot({ assets, tempTile, lightT, talos, lightIcon, resistIcon, sacredIcon, nel("Lightning Bolt") })
local gale = { EocLevel = { Level = 5 }, Classes = { Classes = { { ClassUUID = "wiz", SubClassUUID = "evo", Level = 5 } } },
               Origin = { Origin = "Gale" }, Race = { Race = "human" }, DisplayName = { Name = ts("Gale") } }
entities.CCLevelUpDefinition = { { CCLevelUpDefinition = { Character = gale, LevelUp = { LevelUpData = { Class = "clr", SubClass = "" } } } } }
tick(); dump("Level up Gale 5 -> 6")
expect(BA.Current.build.id == "tempestevoker", "Gale -> Evocation Wizard / Tempest Cleric first")
expect(tempLabel.Text == "* Tempest" and tempGrid.props.Background == RING, "Tempest Domain tile starred + outlined")
expect(lightLabel.Text == "[ForceUpdate]" and lightGrid.props.Background == nil, "Light Domain tile NOT starred by the Light cantrip")
expect(talosLabel.Text == "* Talos", "deity starred at the first Cleric level-up")
expect(lightIcon.props.BorderBrush == ICON and resistIcon.props.BorderBrush == ICON, "planned cantrips outlined")
expect(sacredIcon.props.BorderBrush == CLEAR, "unplanned cantrip not outlined")
expect(uiRoot.kids[8].Text == "Lightning Bolt", "exact labels: Light does not star Lightning Bolt")
entities.CCLevelUpDefinition = nil

-- 10) Feat sub-choice: Shadowheart 7 -> 8 (lightquick: Resilient - Constitution); feat list + passive rows
local resItem, resLabel = tile({ Type = "ls.VMSelectableFeat", Name = "Resilient" })
local alertItem, alertLabel = tile({ Type = "ls.VMSelectableFeat", Name = "Alert" })
local conRow, conTxt, conSrc = passiveRow("Resilient: Constitution")
local wisRow, wisTxt = passiveRow("Resilient: Wisdom")
local strRow2, strName2 = abilityRow("Strength")
setRoot({ assets, resItem, alertItem, conRow, wisRow, strRow2 })
local sh = { EocLevel = { Level = 7 }, Classes = { Classes = { { ClassUUID = "clr", SubClassUUID = "", Level = 7 } } },
             Origin = { Origin = "ShadowHeart" }, Race = { Race = "helf" }, DisplayName = { Name = ts("Shadowheart") } }
BA.Settings.Choices[BA.Norm("ShadowHeart") .. "|" .. BA.Norm("Shadowheart")] = "lightquick"  -- the feat sub-choice lives in lightquick's plan
entities.CCLevelUpDefinition = { { CCLevelUpDefinition = { Character = sh, LevelUp = { LevelUpData = { Class = "clr", SubClass = "" } } } } }
tick(); dump("Level up Shadowheart 7 -> 8")
expect(resLabel.Text == "* Resilient" and alertLabel.Text == "[ForceUpdate]", "feat list: Resilient starred, Alert not")
expect(conTxt.Text == "* Resilient: Constitution" and conSrc.Text == "", "feat sub-choice row starred (name only)")
expect(wisTxt.Text == "[ForceUpdate]", "other feat sub-choice not starred")
expect(strName2.Text == "[ForceUpdate]", "ability rows untouched when the level raises no ability")
entities.CCLevelUpDefinition = nil

-- 11) Ability Improvement rows: Lae'zel 5 -> 6 (bmgiant: +2 STR -> 19). Bracket target, no star; other rows unchanged.
local strRow, strNm = abilityRow("Strength")
local dexRow3, dexNm = abilityRow("Dexterity")
local asiItem, asiLabel = tile({ Type = "ls.VMSelectableFeat", Name = "Ability Improvement" })
setRoot({ assets, asiItem, strRow, dexRow3 })
local lz = { EocLevel = { Level = 5 }, Classes = { Classes = { { ClassUUID = "ftr", SubClassUUID = "", Level = 5 } } },
             Origin = { Origin = "Laezel" }, Race = { Race = "human" }, DisplayName = { Name = ts("Lae'zel") } }
static.ClassDescription.ftr = { Name = "Fighter", DisplayName = ts("Fighter") }
entities.CCLevelUpDefinition = { { CCLevelUpDefinition = { Character = lz, LevelUp = { LevelUpData = { Class = "ftr", SubClass = "" } } } } }
tick(); dump("Level up Lae'zel 5 -> 6")
expect(BA.Current.build.id == "bmgiant", "Lae'zel -> Battle Master (Giantslayer) first")
expect(asiLabel.Text == "* Ability Improvement", "Ability Improvement feat starred")
expect(strNm.Text == "Strength (19, +2)", "ASI row shows the target and the raise, no star: " .. tostring(strNm.Text))
expect(dexNm.Text == "[ForceUpdate]", "ability row the plan does not raise stays unchanged")
entities.CCLevelUpDefinition = nil
tick()
expect(strNm.Text == "Strength", "ASI row restored when the level-up closes")

-- 11b) a bracket text too long for the name column (the row's "-" button covered "Constitution (16, +1") uses the
-- game's short name; the row is still found under it on the next pass and restored to the full name
local conRowB, conNmB = abilityRow("Constitution")
local chaRowB, chaNmB = abilityRow("Charisma")
setRoot({ conRowB, chaRowB })
BA.HL.Apply({}, { CON = { final = 16, bonus = 1 }, CHA = { final = 17, bonus = 2 } })
expect(conNmB.Text == "CON (16, +1)", "long point-buy bracket uses the short name: " .. tostring(conNmB.Text))
expect(chaNmB.Text == "Charisma (17, +2)", "a bracket that fits keeps the full name: " .. tostring(chaNmB.Text))
BA.HL.Apply({}, { CON = { final = 15, bonus = 0 }, CHA = { final = 17, bonus = 2 } })
expect(conNmB.Text == "Constitution (15)", "short-named row found again and updated: " .. tostring(conNmB.Text))
BA.HL.Apply({}, { CON = { final = 16, bonus = 1 } })
BA.HL.Apply({}, nil)
expect(conNmB.Text == "Constitution", "short-named row restored to the full name: " .. tostring(conNmB.Text))

-- 12) Spell swap: Storm Sorcerer 6 -> 7 (stormsorc: Lightning Bolt; replace Witch Bolt with Counterspell)
local wb, cs, lb, mm = spellIcon("Witch Bolt"), spellIcon("Counterspell"), spellIcon("Lightning Bolt"), spellIcon("Magic Missile")
setRoot({ assets, wb, cs, lb, mm, nel("Metamagic: Quickened Spell") })
local tav = { EocLevel = { Level = 6 }, Classes = { Classes = { { ClassUUID = "sor", SubClassUUID = "stm", Level = 4 },
              { ClassUUID = "clr", SubClassUUID = "", Level = 2 } } }, Origin = { Origin = "Generic" }, Race = { Race = "human" },
              DisplayName = { Name = ts("Tav") } }
BA.Settings.Choices["generic|tav"] = "stormsorc"
entities.CCLevelUpDefinition = { { CCLevelUpDefinition = { Character = tav, LevelUp = { LevelUpData = { Class = "sor", SubClass = "" } } } } }
tick(); dump("Level up Storm Sorcerer 6 -> 7")
expect(BA.Current.build.id == "stormsorc", "picked build is remembered")
expect(wb.props.BorderBrush == ICON and cs.props.BorderBrush == ICON, "spell swap: out and in spells outlined")
expect(lb.props.BorderBrush == ICON and mm.props.BorderBrush == CLEAR, "new spell outlined, other spell not")
expect(uiRoot.kids[6].Text == "Metamagic: Quickened Spell", "metamagic from another level not starred")
BA.Settings.Choices["generic|tav"] = nil
-- switching highlighting off restores the outlines
BA.Settings.Highlight = false; BA.HL.Clear()
expect(wb.props.BorderBrush == CLEAR and lb.props.BorderBrush == CLEAR, "outlines restored when highlighting is switched off")
BA.Settings.Highlight = true
entities.CCLevelUpDefinition = nil

-- 12b) Spell icons as the game builds them (CCLib SpellIconTemplate): the Border "border" reads no DataContext;
-- the spell is on the list item's ContentPresenter (ls.VMSpellReference, Spell) and on the elements inside the
-- icon. The view model names the spell by a loca handle (with or without ";1") or by a stats id.
do -- its own scope: the main chunk is near Lua's 200 locals
local LOCA = { hb1e55000g0001g = "Bless", hc0e00000g0002g = "Healing Word", hc0e00000g0003g = "Cure Wounds",
               hc0e00000g0004g = "Command", hc0e00000g0005g = "Command: Halt", hc0e00000g0006g = "Counterspell",
               hc0e00000g0007g = "Shield of Faith", hc0e00000g0008g = "Witch Bolt" }
local STATS = {
  Target_Bless = { DisplayName = "hb1e55000g0001g;1" },
  Target_Bless_2_AI = { DisplayName = "hb1e55000g0001g;1" },
  Target_CureWounds = { DisplayName = "hc0e00000g0003g;1" },
  Target_Command_Container = { DisplayName = "hc0e00000g0004g;1" },
  Target_Command_Halt = { DisplayName = "hc0e00000g0005g;2", SpellContainerID = "Target_Command_Container" },
  Target_ShieldOfFaith = { DisplayName = "hc0e00000g0007g;1" },
}
local locaBefore = Ext.Loca.GetTranslatedString
Ext.Loca.GetTranslatedString = function(h) return LOCA[h] or h end -- like the game: an unknown handle comes back as is
Ext.Stats = { Get = function(id) return STATS[id] end }

local function spellVM(fields) fields.Type = "ls.VMCharacterCreationSpell"; return fields end
local function typed(ty, name, kids, dc) local e = pel(ty, name, kids); e.DataContext = dc; return e end
-- SpellIconTemplate; innerDC = what the level TextBlock inside the icon reads (nil: nothing inside reads)
local function iconOf(innerDC)
  return pel("Border", "border", { typed("Grid", "base", { pel("Rectangle"), typed("Grid", "hover"),
    typed("TextBlock", "LevelText", nil, innerDC) }) }, { BorderBrush = CLEAR })
end
local function refOf(vm) return { Type = "ls.VMSpellReference", Spell = vm } end
-- one item of a spell list: availableSpellTemplate (the list to pick from) or selectedSpellTemplate (the picked
-- / prepared row: slot and cross images before the icon, remover / selector images after it)
local function spellItem(vm, selectedRow, innerDC)
  local icon = iconOf(innerDC)
  local inner = typed("ContentPresenter", nil, { typed("Control", nil, { icon }, vm) }, refOf(vm))
  local cc = typed("ContentControl", "icon", { inner })
  local grid = selectedRow
    and typed("Grid", nil, { typed("Image", "slot"), typed("Image", "cross"), cc, typed("Image", "remover"),
                             typed("Image", "selected"), typed("Border", "empty") })
    or typed("Grid", nil, { cc, typed("Image", "selected") })
  return typed("ContentPresenter", nil, { typed("ls.LSButton", nil, { grid }) }, refOf(vm)), icon
end
local function spellList(items) return typed("ItemsControl", nil, { typed("ItemsPresenter", nil, { typed("WrapPanel", nil, items) }) }) end
local ringed = function(icon) return icon.props.BorderBrush == ICON end

-- Prepare Spells, Shadowheart's respec as a Light Cleric at level 1 (Bless, Healing Word, Guiding Bolt and Shield
-- of Faith planned): the Prepared row and the Known Spells list
local blessHandle = spellVM({ Name = "hb1e55000g0001g;1" })
local hwVM = spellVM({ Name = "hc0e00000g0002g" })
local pBless, pBlessIcon = spellItem(blessHandle, true)
local pHw, pHwIcon = spellItem(hwVM, true)
local pEmpty, pEmptyIcon = spellItem(nil, true)
local kBless, kBlessIcon = spellItem(spellVM({ IDString = "Target_Bless" }), false)
local kCure, kCureIcon = spellItem(spellVM({ IDString = "Target_CureWounds" }), false)
local kHw, kHwIcon = spellItem(hwVM, false)
local kSof, kSofIcon = spellItem(spellVM({ IDString = "Target_ShieldOfFaith" }), false)
local kGb, kGbIcon = spellItem(spellVM({ IDString = "Projectile_GuidingBolt" }), false) -- no stats entry: the id's own name
local kCmd, kCmdIcon = spellItem(spellVM({ IDString = "Target_Command_Container" }), false)
setRoot({ assets, spellList({ pBless, pHw, pEmpty }), spellList({ kSof, kBless, kCure, kHw, kCmd, kGb }) })
BA.Settings.Choices[BA.Norm("ShadowHeart") .. "|" .. BA.Norm("Shadowheart")] = "lightcleric"
entities.CCRespecDefinition = { { CCRespecDefinition = { Definition = {
  Name = "Shadowheart", Abilities = { 0, 0, 6, 7, 0, 9, 2 },
  Definition = { Race = "helf", Subrace = "", Origin = "sh" },
  LevelUpData = { Class = "clr", SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
tick(); dump("Respec Shadowheart: Prepare Spells")
expect(BA.Current.build.id == "lightcleric" and BA.Current.analysis.highlight[BA.Norm("Bless")], "Light Cleric level 1 plans Bless")
expect(ringed(pBlessIcon), "Prepared row: Bless (loca handle with ;1) ringed")
expect(ringed(pHwIcon), "Prepared row: Healing Word ringed")
expect(not ringed(pEmptyIcon), "Prepared row: empty slot not ringed")
expect(ringed(kBlessIcon), "Known list: Bless (stats id) ringed")
expect(ringed(kHwIcon) and ringed(kSofIcon), "Known list: Healing Word and Shield of Faith ringed")
expect(ringed(kGbIcon), "Known list: Guiding Bolt ringed from its id when the stats cannot be read")
expect(not ringed(kCureIcon) and not ringed(kCmdIcon), "Known list: Cure Wounds and Command not ringed")

-- the extender reads no ContentPresenter (types it cannot read): the elements inside the icon still name the spell
local bareItem, bareIcon = spellItem(nil, false, blessHandle)
local bareCure, bareCureIcon = spellItem(nil, false, spellVM({ IDString = "Target_CureWounds" }))
for _, it in ipairs({ bareItem, bareCure }) do -- no DataContext reads on either ContentPresenter
  it.DataContext = nil; it.kids[1].kids[1].kids[1].kids[1].DataContext = nil
end
setRoot({ assets, spellList({ bareItem, bareCure }) })
tick()
expect(ringed(bareIcon) and not ringed(bareCureIcon), "icon read from inside when the list item reads nothing")

-- spell replacement slots and the class summary's preparable spells: an icon in a bare Control, no list item.
-- A list item before it without an icon of its own must not lend it its spell.
local lonely = typed("ContentPresenter", nil, { typed("TextBlock") }, refOf(hwVM))
local slotIcon = iconOf(nil)
local slot = typed("Control", nil, { slotIcon }, spellVM({ IDString = "Target_CureWounds" }))
local slotIcon2 = iconOf(spellVM({ Name = "hc0e00000g0007g" }))
setRoot({ assets, lonely, slot, typed("Control", nil, { slotIcon2 }) })
tick()
expect(not ringed(slotIcon), "an icon without its own spell does not take the previous list item's spell")
expect(ringed(slotIcon2), "replacement / summary slot icon ringed from the elements inside it")

-- a list rebuilt after a pick: the new item can sit at the address of an element read empty before
local function at(addr, e) return setmetatable(e, { __tostring = function() return addr end }) end
local oldCP = at("cp@1", typed("ContentPresenter", nil, { typed("TextBlock") }, nil))
setRoot({ assets, oldCP })
tick()
local reIcon = iconOf(nil)
local newCP = at("cp@1", typed("ContentPresenter", nil, { typed("ls.LSButton", nil, { reIcon }) }, refOf(blessHandle)))
setRoot({ assets, newCP })
tick()
expect(ringed(reIcon), "a rebuilt list item at a reused address is read on the next pass")

-- spell names: upcast and AI variants, container variants, handles with and without the version
local names = BA.HL.SpellNames
expect(names(spellVM({ IDString = "Target_Bless_2_AI" })).bless, "upcast variant id names its spell")
expect(names(spellVM({ IDString = "Target_Command_Halt" })).command, "container variant names its container")
expect(names(spellVM({ Name = "hb1e55000g0001g;1" })).bless and names(spellVM({ Name = "hb1e55000g0001g" })).bless,
  "loca handle read with and without its version")
expect(names(spellVM({ IDString = "Shout_Unknown_Thing" })).unknownthing == nil, "a variant id without stats names nothing")
entities.CCRespecDefinition = nil
BA.Settings.Choices[BA.Norm("ShadowHeart") .. "|" .. BA.Norm("Shadowheart")] = nil
tick()
expect(not ringed(reIcon), "ring removed when the screen closes")
Ext.Stats = nil
Ext.Loca.GetTranslatedString = locaBefore
end

-- 13) Origins and the Dark Urge list
local function firstBuilds(origin, cls)
  local ctx = { mode = "Character Creation", origin = origin, classes = {}, pendingClass = cls and { name = cls } or nil }
  local out = {}
  for i, e in ipairs(BA.RankBuilds(ctx, false)) do out[i] = e.build.id end
  return out
end
local o = firstBuilds("Gale"); expect(o[1] == "tempestevoker" and o[2] == "stormsorc", "Gale: tempestevoker, stormsorc")
o = firstBuilds("ShadowHeart"); expect(o[1] == "lightquick" and o[2] == "lightcleric", "Shadowheart: lightquick, lightcleric")
o = firstBuilds("Laezel"); expect(o[1] == "bmgiant" and o[2] == "sorcadin", "Lae'zel: bmgiant, sorcadin")
o = firstBuilds("Karlach"); expect(o[1] == "giants" and o[2] == "throwzerker" and o[3] == "throw_zerk7_thief3", "Karlach: giants, throwzerker, thrower third")
o = firstBuilds("Wyll"); expect(o[1] == "sorlock" and o[2] == "lockadin" and o[3] == "hexsorlock", "Wyll: sorlock, lockadin, hexsorlock third")
o = firstBuilds("DarkUrge", "Wizard")
expect(o[1] == "throw_zerk5_thief4" and o[2] == "throwzerker", "Dark Urge: fixed thrower list first")
local hasEvoker = false
for i = 3, #o do if o[i] == "evoker" or o[i] == "tempestevoker" then hasEvoker = true end end
expect(hasEvoker, "Dark Urge: class matching follows the fixed list (Wizard -> wizard builds)")
local ids = {}
for _, b in ipairs(BA.Builds) do expect(not ids[b.id], "unique build id " .. b.id); ids[b.id] = true end
expect(BA.BuildById.battlemaster ~= nil and BA.BuildById.evoker ~= nil, "battlemaster and evoker stay in the library")

-- 14) planned ability scores stay at or below 20 and every planned raise matches its picks text
for _, b in ipairs(BA.Builds) do
  local s = BA.PlannedScores(b, 12)
  local okMax = true
  for _, ab in ipairs(BA.ABILITIES) do if s[ab] > 20 then okMax = false end end
  expect(okMax, b.id .. " planned scores <= 20")
  for i, lv in ipairs(b.levels) do
    local txt = table.concat(lv.picks, " ")
    local wantsAsi = false
    for _, h in ipairs(lv.hl) do if h == "Ability Improvement" then wantsAsi = true end end
    if wantsAsi then
      expect(lv.asi ~= nil, b.id .. " L" .. i .. " Ability Improvement has its raise")
    end
  end
end


-- 15) window content: the respec screen of Lae'zel (locked race) with one ability off the plan
local function rowsOf(list, style)
  local out = {}
  for _, r in ipairs(list) do if not style or r.style == style then out[#out + 1] = r.text end end
  return out
end
local lz = { mode = "Respec", level = 1, name = "Lae'zel", origin = "Laezel", race = { display = "Githyanki" },
  pendingClass = { name = "Fighter" }, classes = { { name = "Fighter", display = "Fighter", level = 1 } },
  abilities = { STR = 15, DEX = 12, CON = 15, INT = 8, WIS = 14, CHA = 8 }, racial = { STR = 2, CON = 1 } }
local lzEntry = BA.RankBuilds(lz, false)[1]
expect(lzEntry.build.id == "bmgiant", "Lae'zel respec recommends bmgiant")
local out = BA.UI.Outline(lz, lzEntry, BA.Analyse(lz, lzEntry.build))
local skillRows, raceRows = 0, {}
for _, t in ipairs(rowsOf(out.main)) do
  if t:find("^Skills:") then skillRows = skillRows + 1 end
  if t:find("^Race:") then raceRows[#raceRows + 1] = t end
end
expect(skillRows == 1, "one Skills line on the respec screen (class share not repeated): " .. skillRows)
expect(#raceRows == 1 and raceRows[1] == "Race: Githyanki (locked for Lae'zel)", "locked race shown short: " .. tostring(raceRows[1]))
local why = rowsOf(out.main, "note")[1] or ""
expect(why:find("^Best for Lae'zel%. Stays Fighter") ~= nil and not why:find("locked"), "why line: origin name, no repeated race: " .. why)
local warns, oks = rowsOf(out.main, "warn"), rowsOf(out.main, "ok")
expect(#warns == 1 and warns[1]:find("^DEX: 12 %-> set 10") ~= nil, "the one ability off the plan gets its own row: " .. tostring(warns[1]))
expect(#oks == 1 and oks[1] == "Matches the plan: class", "matching choices in one row, locked race left out: " .. tostring(oks[1]))
local hasNote = false
for _, t in ipairs(rowsOf(out.about)) do if t:find("already a Fighter") then hasNote = true end end
expect(hasNote, "build note moves to the folded About section")
lz.abilities.DEX = 10
out = BA.UI.Outline(lz, lzEntry, BA.Analyse(lz, lzEntry.build))
oks = rowsOf(out.main, "ok")
expect(#oks == 1 and oks[1] == "All match the plan: class, abilities" and #rowsOf(out.main, "warn") == 0, "all choices fine: one green row: " .. tostring(oks[1]))
lz.pendingClass = { name = "Wizard" }
out = BA.UI.Outline(lz, lzEntry, BA.Analyse(lz, lzEntry.build))
local bad = rowsOf(out.main, "bad")
expect(#bad == 1 and bad[1]:find("take Fighter") ~= nil, "wrong class gets a red row: " .. tostring(bad[1]))
-- the planned point buy with the racial +2/+1 on other abilities ends on other final scores
local te = BA.BuildById.tempestevoker
local gale = { mode = "Respec", level = 1, name = "Gale", origin = "Gale", race = { display = "Human" },
  pendingClass = { name = te.levels[1].cls }, classes = { { name = te.levels[1].cls, display = te.levels[1].cls, level = 1 } },
  abilities = {}, racial = { [te.plus2] = 2, [te.plus1] = 1 } }
for _, ab in ipairs(BA.ABILITIES) do gale.abilities[ab] = te.base[ab] end
local galeEntry = { build = te, reason = "" }
out = BA.UI.Outline(gale, galeEntry, BA.Analyse(gale, te))
oks = rowsOf(out.main, "ok")
expect(oks[1] == "All match the plan: class, abilities", "planned point buy and racial bonus: abilities match: " .. tostring(oks[1]))
local wrong = te.plus2 == "CON" and "DEX" or "CON"
gale.racial = { [wrong] = 2, STR = 1 }
out = BA.UI.Outline(gale, galeEntry, BA.Analyse(gale, te))
oks, warns = rowsOf(out.main, "ok"), rowsOf(out.main, "warn")
local namesBonus = false
for _, w in ipairs(warns) do if w:find("^" .. te.plus2 .. ": racial bonus %+0 %-> make it %+2") then namesBonus = true end end
expect(oks[1] == "Matches the plan: class" and namesBonus,
  "planned point buy, racial bonus elsewhere: abilities need a change naming the bonus: " .. tostring(oks[1]) .. " / " .. tostring(warns[1]))
gale.racial = {}
out = BA.UI.Outline(gale, galeEntry, BA.Analyse(gale, te))
expect(rowsOf(out.main, "ok")[1] == "All match the plan: class, abilities", "racial choices unread: the point buy alone decides")
local lv = { mode = "Level Up", level = 5, name = "Lae'zel", origin = "Laezel", race = { display = "Githyanki" },
  pendingClass = { name = "Fighter" }, classes = { { name = "Fighter", display = "Fighter", level = 4 } } }
out = BA.UI.Outline(lv, lzEntry, BA.Analyse(lv, lzEntry.build))
local items = rowsOf(out.main, "item")
expect(items[1] == "Level 5: Fighter" and #items == 1, "level-up: only this level's class and picks: " .. tostring(items[1]))
local lq
for _, b in ipairs(BA.Builds) do if b.id == "lightquick" then lq = b end end
local lvc = { mode = "Level Up", level = 2, name = "Tav", race = { display = "Rock Gnome" },
  pendingClass = { name = "Cleric" }, classes = { { name = "Cleric", display = "Cleric", level = 1 } } }
local hlc = BA.Analyse(lvc, lq).highlight
expect(hlc[BA.Norm("Bless")] and hlc[BA.Norm("Healing Word")] and hlc[BA.Norm("Shield of Faith")],
  "level-up Prepare Spells: the spells the plan prepared at level 1 are ringed again at level 2")
expect(not hlc[BA.Norm("Guidance")] and not hlc[BA.Norm("Medicine")],
  "level-up: earlier cantrips and skills are not starred again")
lvc.level = 3
hlc = BA.Analyse(lvc, lq).highlight
expect(hlc[BA.Norm("Spiritual Weapon")] and hlc[BA.Norm("Bless")], "level-up to 3: this level's and earlier prepared spells")

-- an origin's own background is named only to that origin: a hireling on the same build gets the plain note
local function bgRow(origin, id)
  local c = { mode = "Respec", level = 1, name = "x", origin = origin, race = { display = "Human" },
    pendingClass = { name = "Cleric" }, classes = { { name = "Cleric", display = "Cleric", level = 1 } } }
  local e = { build = BA.BuildById[id], reason = "" }
  for _, t in ipairs(rowsOf(BA.UI.Outline(c, e, BA.Analyse(c, e.build)).main, "item")) do
    if t:find("^Background:") then return t end
  end
end
expect(bgRow("Generic", "lightquick") == "Background: Acolyte (Insight, Religion)", "hireling on Shadowheart's build: plain background: " .. tostring(bgRow("Generic", "lightquick")))
expect(bgRow("ShadowHeart", "lightquick") == "Background: Acolyte (Shadowheart's own: Insight, Religion)", "Shadowheart: her own background: " .. tostring(bgRow("ShadowHeart", "lightquick")))
expect(bgRow("Laezel", "bmgiant") == "Background: Soldier (Lae'zel's own: Athletics, Intimidation)", "Lae'zel: her own background: " .. tostring(bgRow("Laezel", "bmgiant")))
local namedOrigin = {}
for _, b in ipairs(BA.Builds) do
  if b.background:find("'s own") or (b.bgOwner and not BA.Origins[BA.Norm(b.bgOwner)]) then namedOrigin[#namedOrigin + 1] = b.id end
end
expect(#namedOrigin == 0, "no build names an origin in its shared background text, every bgOwner is an origin: " .. table.concat(namedOrigin, ", "))

-- 16) placement: beside the game's left panel in the menus, the old spot outside, the player's move kept
local pos1, size1 = BA.UI.DockRect(2560, 1600)
local s16 = 1600 / 2160
expect(math.abs(pos1[2] - 148 * s16) < 0.5 and math.abs(pos1[2] + size1[2] - 1852 * s16) < 0.5,
  string.format("dock top / bottom = the left panel's frame: %.0f-%.0f", pos1[2], pos1[2] + size1[2]))
expect(math.abs(pos1[1] - 1530 * s16) < 0.5 and pos1[1] + size1[1] <= 2560 - 790 * s16 + 0.5,
  string.format("dock left of the summary panel: x %.0f-%.0f", pos1[1], pos1[1] + size1[1]))
local pos2, size2 = BA.UI.DockRect(1920, 1080)
expect(math.abs(pos2[2] - 74) < 0.5 and math.abs(size2[2] - 852) < 0.5, "dock scales with the screen height (1080p)")
local w = BA.UI.window
local placed = {}
rawset(w, "SetPos", function(_, p) placed[#placed + 1] = { pos = p } end)
rawset(w, "SetSize", function(_, sz) placed[#placed].size = sz end)
Ext.IMGUI.GetViewportSize = function() return { 2560, 1600 } end
BA.UI.placement, BA.UI.userPlaced = nil, nil
entities.ClientControl = nil
entities.CCRespecDefinition = { { CCRespecDefinition = { Definition = {
  Name = "Shadowheart", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
  Definition = { Race = "helf", Subrace = "", Origin = "sh" },
  LevelUpData = { Class = "clr", SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
tick(); log = {}
local last = placed[#placed]
expect(w.Open == true and last and math.abs(last.pos[1] - pos1[1]) < 0.5 and math.abs(last.size[2] - size1[2]) < 0.5,
  "respec auto-open docks the window beside the left panel")
rawset(w, "LastPosition", { last.pos[1], last.pos[2] }); rawset(w, "LastSize", { last.size[1], last.size[2] })
tick(); log = {}
local n = #placed
rawset(w, "LastPosition", { 300, 200 }) -- the player drags the window
tick(); log = {}
expect(BA.UI.userPlaced == true, "a move by the player is noticed")
BA.UI.placement.kind = "free"; BA.UI.Place(true)
expect(#placed == n, "a moved window is never put back")
rawset(w, "LastSize", { 600, 900 })
tick(); log = {}
expect(BA.UI.widthPx == 600, "text re-wraps to the player's width")
entities.CCRespecDefinition = nil
tick(); log = {}
Ext.IMGUI.GetViewportSize = nil

-- 17) Gear: Loot Advisor's sets for the selected build, one folded section per set with a list per act, a spoiler
-- note above them and a line pointing to Loot Advisor; without Loot Advisor (or without sets) only that line
local LA_UUID = "af37374f-f532-421a-b778-a24e17255c7e"
local loaded = {}
Ext.Mod = { IsModLoaded = function(u) return loaded[u] == true end }
local function items(...)
  local out = {}
  for i, n in ipairs({ ... }) do out[i] = { slot = "S" .. i, slotName = "Slot " .. i, name = n, id = "ID_" .. n } end
  return out
end
local calls = {}
local stubSets = { char = "laezel", build = "x", sets = {
  { { name = "Best overall", items = items("Sword", "Helm") }, { name = "Best overall", items = items("Axe") },
    { name = "Giant Slayer", items = items("Club", "Cap", "Ring") } },
  { nil, { name = "Crits", items = items("Pike") }, { name = "Crits", items = items("Maul") } },
  { [3] = { name = "Tank", items = items("Shield") } } } }
stubSets.sets[1][1].items[1].owned = true
stubSets.sets[1][1].items[2].onlyOwned = true
local function stubApi(result)
  return { GearSets = function(ck, id, n) calls[#calls + 1] = { ck, id, n }; return result end }
end

expect(BA.Gear.Api() == nil, "Loot Advisor not loaded: no gear api")
local g = BA.Gear.Outline(lz, lzEntry.build, nil)
expect(#g.sets == 0 and g.header == nil and g.ref == "Install Loot Advisor for gear sets.",
  "Loot Advisor missing: only the pointer line, no sections: " .. tostring(g.ref))
loaded[LA_UUID] = true
Mods = { LootAdvisor = { LA = {} } }
expect(BA.Gear.Api() == nil, "a Loot Advisor without the api: no gear api")
Mods.LootAdvisor.LA.Api = stubApi(stubSets)
expect(BA.Gear.Api() == Mods.LootAdvisor.LA.Api, "Loot Advisor loaded: its api is used")
loaded[LA_UUID] = nil
expect(BA.Gear.Api() == nil, "Loot Advisor's table without the mod loaded: not used")
loaded[LA_UUID] = true

g = BA.Gear.Outline(lz, lzEntry.build, BA.Gear.Api())
local last = calls[#calls]
expect(last and last[1] == "laezel" and last[2] == lzEntry.build.id and last[3] == 3,
  "sets asked for the origin and the selected build, three at most")
expect(#g.sets == 3, "three gear sets: " .. #g.sets)
local s1 = g.sets[1]
expect(s1.title == "Gear set 1: Best overall / Giant Slayer", "set 1 title names its sets: " .. tostring(s1.title))
expect(#s1.acts == 3 and s1.acts[1].title == "Act 1: Best overall" and s1.acts[3].title == "Act 3: Giant Slayer",
  "set 1: a list per act, titled with the act and the set name")
expect(s1.acts[1].items[1] == "Slot 1: Sword (you have it)", "owned item marked: " .. tostring(s1.acts[1].items[1]))
expect(s1.acts[1].items[2] == "Slot 2: Helm (only if you already have it)",
  "an earlier act's item marked only-if-owned: " .. tostring(s1.acts[1].items[2]))
expect(#g.sets[2].acts == 2 and g.sets[2].acts[1].title == "Act 2: Crits", "an act without that set is left out")
expect(#g.sets[3].acts == 1 and g.sets[3].acts[1].title == "Act 3: Tank", "set 3 with one act")
expect(g.header == "Gear from Loot Advisor (spoilers: item names)", "spoiler note above the sets")
expect(g.ref == "Where to find them and live tracking: Loot Advisor (F6) and its Sets page.", "pointer to Loot Advisor")
Mods.LootAdvisor.LA.Api = stubApi(nil)
g = BA.Gear.Outline(lz, lzEntry.build, BA.Gear.Api())
expect(#g.sets == 0 and g.header == nil and g.ref:find("no gear sets for this build") ~= nil,
  "no sets for the build: only the pointer line: " .. tostring(g.ref))

-- the window: three collapsed sections in place of the old Gear part; without Loot Advisor only the pointer line
local function headers()
  local out = {}
  for _, n in ipairs(BA.UI.content.children) do
    if n.kind == "CollapsingHeader" then out[#out + 1] = n.Label end
  end
  return out
end
local function logged(s) for _, l in ipairs(log) do if l:find(s, 1, true) then return true end end return false end
local lzAnalysis = BA.Analyse(lz, lzEntry.build)
Mods.LootAdvisor.LA.Api = stubApi(stubSets)
log = {}
BA.UI.Render(lz, { lzEntry }, 1, lzAnalysis)
local hs = headers()
local gearHs = {}
for _, h in ipairs(hs) do if h:find("^Gear set") then gearHs[#gearHs + 1] = h end end
expect(#gearHs == 3, "window: three gear set sections: " .. table.concat(hs, " | "))
expect(not logged("Gear & tips") and not logged("Key gear"), "window: the old Gear part is gone")
expect(logged("SeparatorText: Gear from Loot Advisor (spoilers: item names)"), "window: spoiler note in the Gear header")
expect(logged("Act 1: Best overall") and logged("Slot 1: Sword (you have it)"), "window: the act lists inside the sections")
expect(logged("Where to find them and live tracking: Loot Advisor (F6)"), "window: pointer to Loot Advisor")
loaded[LA_UUID] = nil
log = {}
BA.UI.Render(lz, { lzEntry }, 1, lzAnalysis)
gearHs = {}
for _, h in ipairs(headers()) do if h:find("^Gear set") then gearHs[#gearHs + 1] = h end end
expect(#gearHs == 0 and not logged("spoilers: item names") and logged("Install Loot Advisor for gear sets."),
  "window without Loot Advisor: the pointer line only")
expect(logged("Respec any time at camp with Withers"), "window: the Withers tip moved to About this build")

-- Loot Advisor's real data and api (the sibling checkout), as the game loads both mods
if LA_LUA then
  for _, f in ipairs({ "Shared/Common.lua", "Shared/LootData.lua", "Shared/ModData.lua", "Shared/Logic.lua",
                       "Shared/Api.lua" }) do dofile(LA_LUA .. f) end
  Mods.LootAdvisor.LA = LA
  loaded[LA_UUID] = true
  local ast = { mode = "Party", name = "Astarion", origin = "Astarion" }
  g = BA.Gear.Outline(ast, BA.BuildById.thx, BA.Gear.Api())
  local acts = g.sets[1] and #g.sets[1].acts or 0
  expect(#g.sets >= 1 and acts == 3, "Loot Advisor data: Astarion's thx sets, set 1 with all three acts: " .. #g.sets)
  local okLines = true
  for _, set in ipairs(g.sets) do
    for _, a in ipairs(set.acts) do
      for _, l in ipairs(a.items) do if not l:find("^[%w ]+: %S") then okLines = false end end
    end
  end
  expect(okLines, "Loot Advisor data: every line is 'slot: item'")
  local tav = { mode = "Party", name = "Tav", origin = "Generic" }
  g = BA.Gear.Outline(tav, BA.BuildById.sorcadin, BA.Gear.Api())
  expect(#g.sets >= 1, "Loot Advisor data: a Tav on Sorcadin gets that build's sets")
  local without
  for _, b in ipairs(BA.Builds) do
    if not LA.Api.GearSets(nil, b.id) then without = b end
  end
  if without then
    g = BA.Gear.Outline(tav, without, BA.Gear.Api())
    expect(#g.sets == 0 and g.ref == BA.Gear.REF_NO_SETS, "Loot Advisor data: " .. without.id .. " has no sets: pointer only")
  end
  print("Loot Advisor data checked: " .. LA_LUA)
end
loaded[LA_UUID] = nil
Mods = nil
log = {}

-- 18) level-up in multiplayer, at a multiclass level, and right after the screen opens
do
local function lu(ch, cls) return { CCLevelUpDefinition = { Character = ch, LevelUp = { LevelUpData = { Class = cls, SubClass = "" } } } } end
local function paladin6(user)
  return { EocLevel = { Level = 6 }, Classes = { Classes = { { ClassUUID = "pal", SubClassUUID = "ven", Level = 6 } } },
           Origin = { Origin = "Generic" }, Race = { Race = "horc" }, DisplayName = { Name = ts("Tav") },
           UserReservedFor = user and { UserID = user } or nil }
end
local function wizard3(user)
  return { EocLevel = { Level = 3 }, Classes = { Classes = { { ClassUUID = "wiz", SubClassUUID = "evo", Level = 3 } } },
           Origin = { Origin = "Gale" }, Race = { Race = "human" }, DisplayName = { Name = ts("Gale") },
           UserReservedFor = user and { UserID = user } or nil }
end
-- this client's player (user 1) controls a third character; user 2 levels Gale at the same time
local ctl = paladin6(1); ctl.ClientControl = {}; ctl.DisplayName = { Name = ts("Karlach") }; ctl.Origin = { Origin = "Karlach" }
entities.ClientControl = { ctl }
local mine, theirs = lu(paladin6(1), "pal"), lu(wizard3(2), "wiz")
local face = pel("Grid", nil, { pel("Image", "image") })
local addBtn = pel("ls.LSButton", "AddClassButton", { face })
setRoot({ assets, addBtn })
entities.CCLevelUpDefinition = { theirs, mine }
tick(); dump("Multiplayer level-up, other player's definition first")
expect(BA.Current.ctx.mode == "Level Up" and BA.Current.ctx.name == "Tav", "multiplayer: follows the own player's level-up")
entities.CCLevelUpDefinition = { mine, theirs }
tick(); log = {}
expect(BA.Current.ctx.name == "Tav", "multiplayer: still the own level-up when the order changes")
entities.CCLevelUpDefinition = { theirs }
tick(); log = {}
expect(BA.Current.ctx.mode == "Party", "multiplayer: another player's level-up alone is not shown")
-- the other player's character carries ClientControl here too: that does not make it this player's
local driven = wizard3(2); driven.ClientControl = {}
entities.ClientControl = { driven, ctl }
entities.CCLevelUpDefinition = { lu(driven, "wiz") }
tick(); log = {}
expect(BA.Current.ctx.mode == "Party" and BA.Current.ctx.name == "Karlach",
  "multiplayer: the other player's controlled character is neither levelled nor shown here: " .. tostring(BA.Current.ctx.name))
expect(BA.UI.window.Open ~= true, "multiplayer: no window for the other player's level-up")
entities.CCLevelUpDefinition = { lu(driven, "wiz"), lu(paladin6(1), "pal") }
tick(); log = {}
expect(BA.Current.ctx.name == "Tav", "multiplayer: both levelling, the own one is taken")
-- owners unreadable: the definition shown first stays, whatever the order
entities.ClientControl = nil
local a1, b1 = lu(paladin6(nil), "pal"), lu(wizard3(nil), "wiz")
entities.CCLevelUpDefinition = { a1, b1 }
tick(); log = {}
local first = BA.Current.ctx.name
entities.CCLevelUpDefinition = { b1, a1 }
tick(); log = {}
expect(BA.Current.ctx.name == first, "owners unknown: the window keeps the definition it showed: " .. tostring(BA.Current.ctx.name))
entities.CCLevelUpDefinition = nil
tick(); log = {}

-- multiclass level: Paladin 6 -> 7 is Sorcerer (sorcadin), a class the character does not have yet
entities.CCLevelUpDefinition = { lu(paladin6(nil), "pal") }
tick(); dump("Level up 6 -> 7, new class")
expect(BA.Current.analysis.classMove == "add" and BA.Current.analysis.ringAddClass == true, "new class: Add Class step")
expect(face.props.Background == RING, "Add Class button ringed while the class is still Paladin")
local subs7 = rowsOf(BA.UI.Outline(BA.Current.ctx, { build = BA.Current.build, reason = "" }, BA.Current.analysis).main, "sub")
expect(subs7[1] and subs7[1]:find("click Add Class", 1, true) ~= nil and subs7[1]:find("Sorcerer", 1, true) ~= nil,
  "window: the new class starts with Add Class: " .. tostring(subs7[1]))
entities.CCLevelUpDefinition = { lu(paladin6(nil), "rog") } -- Add Class clicked: the first unused class is selected
tick(); log = {}
expect(BA.Current.analysis.ringAddClass == false and face.props.Background == CLEAR, "ring removed once the new classes are offered")
entities.CCLevelUpDefinition = nil
tick(); log = {}

-- a level in another class the character has: the carousel icon of that class is ringed
local function sideItem(name, vm)
  local holder = pel("Grid", nil, { pel("Image", "icon"), pel("Rectangle", "monochromeIcon") })
  local root = pel("StackPanel", "ClassRoot", { pel("Grid", nil, { pel("Rectangle", "LevelBackground"), holder }) })
  local c = pel("Control", name, { root }); c.DataContext = vm
  return c, holder
end
local left, leftHolder = sideItem("CarouselLeftItem", { Type = "ls.VMSelectableClass", Name = "Cleric" })
local right, rightHolder = sideItem("CarouselRightItem", { Type = "ls.VMSelectableClass", Name = "Sorcerer" })
local face2 = pel("Grid", nil, { pel("Image", "image") })
setRoot({ assets, left, right, pel("ls.LSButton", "AddClassButton", { face2 }) })
local tav = { EocLevel = { Level = 6 }, Classes = { Classes = { { ClassUUID = "sor", SubClassUUID = "stm", Level = 4 },
              { ClassUUID = "clr", SubClassUUID = "", Level = 2 } } }, Origin = { Origin = "Generic" }, Race = { Race = "human" },
              DisplayName = { Name = ts("Tav") } }
BA.Settings.Choices["generic|tav"] = "stormsorc"
entities.CCLevelUpDefinition = { lu(tav, "clr") }
tick(); dump("Level up 6 -> 7, switch to Sorcerer")
expect(BA.Current.analysis.classMove == "switch" and not BA.Current.analysis.ringAddClass, "existing class: switch, no Add Class")
expect(rightHolder.props.Background == RING and leftHolder.props.Background == nil, "carousel: the plan's class icon ringed, the other not")
expect(face2.props.Background == nil, "Add Class button not ringed for a class the character has")
entities.CCLevelUpDefinition = nil
tick(); log = {}
expect(rightHolder.props.Background == CLEAR, "carousel ring removed when the screen closes")
BA.Settings.Choices["generic|tav"] = nil

-- the highlight follows the screen within a fraction of a second, not on the next once-a-second pass
local function shortTick(ms)
  now = now + ms
  for _, f in ipairs(subs.Tick) do f() end
  local q = deferred; deferred = {}
  for _, f in ipairs(q) do f() end
end
local face3 = pel("Grid", nil, { pel("Image", "image") })
setRoot({ assets, pel("ls.LSButton", "AddClassButton", { face3 }) })
shortTick(250)
entities.CCLevelUpDefinition = { lu(paladin6(nil), "pal") }
shortTick(250)
expect(face3.props.Background == RING, "Add Class ring within 250 ms of the level-up screen opening")
entities.CCLevelUpDefinition = nil
tick(); log = {}

-- a row that reads empty while the screen fills in is read again on a fresh pass
local cpRow, cpTxt = passiveRow("Defence")
local vm = cpRow.DataContext
cpRow.DataContext = nil
setRoot({ cpRow })
local want = { [BA.Norm("Defence")] = "Defence" }
BA.HL.Apply(want, nil, nil, {})
cpRow.DataContext = vm
BA.HL.Apply(want, nil, nil, { fresh = true })
expect(cpTxt.Text == "* Defence", "fresh pass reads a row that was empty a moment ago")
BA.HL.Clear()
end

-- 19) whose screen it is, a saved build per character, classes no build uses, the bare hotkey
do
static.ClassDescription.art = { Name = "Echo_Artificier", DisplayName = ts(" Artificer") } -- as that mod writes them
static.ClassDescription.smith = { Name = "BattleSmith", DisplayName = ts("Battle Smith"), ParentGuid = "art" }
static.ClassDescription.bmsub = { Name = "BattleMaster", DisplayName = ts("Battle Master"), ParentGuid = "ftr" }
static.ClassDescription.ftr = { Name = "Fighter", DisplayName = ts("Fighter") }
-- user: the owner on this client (1 = this player, nil = unreadable), as Script Extender's _C() reads it
local function char(uuid, name, user, classes)
  local level = 0
  for _, c in ipairs(classes) do level = level + c.Level end
  return { Uuid = { EntityUuid = uuid }, EocLevel = { Level = level }, Classes = { Classes = classes },
           Origin = { Origin = "Generic" }, Race = { Race = "human" }, DisplayName = { Name = ts(name) },
           ClientControl = {}, ClientCharacter = user and { ReservedUserID = user } or nil }
end
local function cls(guid, level, sub) return { ClassUUID = guid, SubClassUUID = sub or "", Level = level } end
local function lu(ch, guid)
  return { CCLevelUpDefinition = { Character = ch, LevelUp = { LevelUpData = { Class = guid, SubClass = "" } } } }
end
local function page(name, dc) local w = pel("ui::UIWidget", name); w.DataContext = dc; return w end
local function levelPage(uuid, name)
  return page(name or "CharacterLevelUp", { Type = "gui::DCCharacterLevelUp", LevelUpCharacter = { EntityUUID = uuid } })
end
local hud = page("PlayerPortraits")
local pal, ftr = nel("Paladin"), nel("Fighter")
local function screen(...) setRoot({ pel("Grid", "ContentRoot", { hud, assets, ... }), pal, ftr }) end
local function settle() tick(); tick(); log = {} end
local function closeAll()
  entities.CCLevelUpDefinition, entities.CCRespecDefinition, entities.CCCharacterDefinition = nil, nil, nil
  screen(); settle()
end
local function key(mods, k)
  for _, f in ipairs(subs.KeyInput) do f({ Event = "KeyDown", Key = k or "F7", Repeat = false, Modifiers = mods }) end
end
local saved = BA.Settings.Choices
local function choices(t) BA.Settings.Choices, BA.Settings.NamedBy, BA.Settings.ByHand, BA.Settings.Fresh = t, {}, {}, {} end
choices({})

-- the level-up page names its own character; owners unreadable, both characters controlled
local mineTav = char("u-mine", "Tav", nil, { cls("pal", 6, "ven") })
local theirTav = char("u-their", "Tav", nil, { cls("ftr", 4, "bmsub") })
entities.ClientControl = { theirTav, mineTav }
entities.CCLevelUpDefinition = { lu(theirTav, "ftr") }
screen(); settle()
expect(BA.Current.ctx == nil or BA.Current.ctx.mode == "Party", "no level-up page here, owners unknown: not shown as a level-up")
expect(BA.UI.window.Open ~= true, "no level-up page here: the window stays closed")
for _, pg in ipairs({ "CharacterLevelUp", "CharacterLevelUp_c" }) do
  for i, defs in ipairs({ { lu(theirTav, "ftr"), lu(mineTav, "pal") }, { lu(mineTav, "pal"), lu(theirTav, "ftr") } }) do
    entities.CCLevelUpDefinition = defs
    screen(levelPage("u-mine", pg)); settle()
    expect(BA.Current.ctx.mode == "Level Up" and BA.Current.ctx.level == 7 and BA.UI.window.Open == true,
      pg .. " order " .. i .. ": the page's own character is followed")
  end
end
-- the page is under the pause menu: still the same level-up
local menu = pel("ui::UIWidget", "GameMenu", nil, { Visibility = "Visible" })
screen(levelPage("u-mine"), menu); settle()
expect(BA.Current.ctx.mode == "Level Up" and BA.UI.window.Open ~= true, "pause menu over the level-up: still followed, window aside")
screen(levelPage("u-mine")); settle()
expect(BA.UI.window.Open == true, "pause menu closed: the window is back")
closeAll()
expect(BA.UI.window.Open ~= true, "level-up page closed: the window closes")

-- either sign is enough: an own character's level-up shows although the page cannot be read
local own = char("u-own", "Own", 1, { cls("pal", 6, "ven") })
entities.ClientControl = { own }
entities.CCLevelUpDefinition = { lu(own, "pal") }
screen(); settle()
expect(BA.Current.ctx.mode == "Level Up" and BA.UI.window.Open == true, "the own character's level-up shows without a readable page")
screen(page("CharacterLevelUp", nil)); settle()
expect(BA.Current.ctx.mode == "Level Up", "a level-up page without a readable character: the own one")
closeAll()

-- a respec page here while the other player levels up
entities.ClientControl = { theirTav, mineTav }
entities.CCLevelUpDefinition = { lu(theirTav, "ftr") }
entities.CCRespecDefinition = { { CCRespecDefinition = { Definition = { Name = "Tav", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
  Definition = { Race = "human", Subrace = "", Origin = "tav" },
  LevelUpData = { Class = "clr", SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
for _, pg in ipairs({ "CharacterRespec", "CharacterRespec_c" }) do
  screen(page(pg)); settle()
  expect(BA.Current.ctx.mode == "Respec", pg .. ": the respec, not the other player's level-up: " .. tostring(BA.Current.ctx.mode))
end
screen(menu); settle()
expect(BA.Current.ctx.mode == "Respec", "the respec page is gone from the tree under the pause menu: still followed")
screen(); settle()
expect(BA.Current.ctx == nil or BA.Current.ctx.mode == "Party", "the other player's respec is not shown without a page here")
closeAll()

-- two Tavs with the same name keep their own builds; today's "origin|name" entries still count
choices({ ["generic|tav"] = "throwzerker" })
local tavA, tavB = char("u-a", "Tav", 1, { cls("ftr", 4, "bmsub") }), char("u-b", "Tav", 1, { cls("pal", 6, "ven") })
local function pick(id)
  for i, e in ipairs(BA.UI.ranked) do
    if e.build and e.build.id == id then BA.UI.combo.SelectedIndex = i - 1; BA.UI.combo.OnChange(BA.UI.combo); return true end
  end
  return false
end
local function follow(ch) entities.ClientControl = { ch }; settle() end
follow(tavA)
expect(BA.Current.build.id == "throwzerker", "a build saved under origin|name is kept: " .. tostring(BA.Current.build.id))
follow(tavB)
expect(BA.Current.build.id == "sorcadin", "a second Tav starts with its own recommendation: " .. tostring(BA.Current.build.id))
expect(pick("oathbreaker"), "the second Tav's list offers the Oathbreaker")
settle()
expect(BA.Current.build.id == "oathbreaker", "the second Tav's pick is used")
follow(tavA)
expect(BA.Current.build.id == "throwzerker", "the first Tav keeps its build: " .. tostring(BA.Current.build.id))
follow(tavB)
expect(BA.Current.build.id == "oathbreaker", "the second Tav keeps its build: " .. tostring(BA.Current.build.id))
expect(BA.Settings.Choices["generic|tav"] == "oathbreaker", "the last pick stays under origin|name for an older Loot Advisor")
follow(char("u-c", "Tav", 1, { cls("clr", 3) }))
expect(BA.Current.build.id == "lightquick", "a third Tav without a pick is not given another one's: " .. tostring(BA.Current.build.id))
-- two characters that look the same in every way but their UUID: the pick goes to the one shown
do
local twinA, twinB = char("u-t1", "Twin", 1, { cls("ftr", 4, "bmsub") }), char("u-t2", "Twin", 1, { cls("ftr", 4, "bmsub") })
follow(twinA); follow(twinB)
pick("throwzerker"); settle()
expect(BA.Current.build.id == "throwzerker" and BA.Settings.Choices["u-t1"] == nil, "a twin's pick is its own")
end
-- a pick made during the respec belongs to the character that is respecced
follow(tavA)
entities.CCRespecDefinition = { { CCRespecDefinition = { Definition = { Name = "Tav", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
  Definition = { Race = "human", Subrace = "", Origin = "tav" },
  LevelUpData = { Class = "ftr", SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
screen(page("CharacterRespec")); settle()
expect(BA.Current.ctx.mode == "Respec" and BA.Current.build.id == "throwzerker", "respec: the character's own saved build")
expect(pick("battlemaster"), "respec: another build can be picked"); settle()
closeAll(); follow(tavA)
expect(BA.Current.build.id == "battlemaster", "the respec pick stays with that character: " .. tostring(BA.Current.build.id))
follow(tavB)
expect(BA.Current.build.id == "oathbreaker", "the other Tav is not touched by it: " .. tostring(BA.Current.build.id))

-- a class no build uses: no window, no marks, no recommendation, also with an old saved build under that name
do
choices({ ["generic|tav"] = "sorcadin" })
local smith = char("u-smith", "Tav", 1, { cls("art", 3, "smith") })
entities.ClientControl = { smith }
entities.CCLevelUpDefinition = { lu(smith, "art") }
screen(levelPage("u-smith")); settle()
expect(BA.Current.ctx.mode == "Level Up" and BA.Current.build == nil, "Artificer: no build recommended: "
  .. tostring(BA.Current.build and BA.Current.build.id))
expect(BA.UI.window.Open ~= true, "Artificer: the window does not open by itself")
expect(pal.Text == "Paladin" and ftr.Text == "Fighter", "Artificer: nothing starred: " .. pal.Text .. ", " .. ftr.Text)
log = {}; key(nil)
local said = table.concat(log, " | ")
expect(BA.UI.window.Open == true and said:find("no build", 1, true) ~= nil and said:find("Artificer", 1, true) ~= nil,
  "Artificer: F7 says there is no build: " .. said)
settle()
expect(BA.UI.window.Open == true, "Artificer: the window opened with F7 stays open")
expect(pick("sorcadin"), "Artificer: a build can be picked by hand"); settle()
expect(BA.Current.build and BA.Current.build.id == "sorcadin" and pal.Text == "* Paladin", "Artificer: the picked build is followed")
said = BA.Current.analysis.warnings[1]
for _, chk in ipairs(BA.Current.analysis.checks) do said = said .. " | " .. chk.text end
expect(said:find(", Artificer 3/0", 1, true) and said:find("Class this level: Artificer ->", 1, true),
  "Artificer: the window uses the class's display name: " .. said)
expect(BA.Settings.Choices["u-smith"] == "sorcadin", "Artificer: the pick is saved where Loot Advisor reads it")
BA.UI.combo.SelectedIndex = 0; BA.UI.combo.OnChange(BA.UI.combo); settle()
expect(BA.Current.build == nil and pal.Text == "Paladin", "Artificer: the pick can be undone and its stars go")
expect(BA.UI.window.Open == true, "Artificer: undoing the pick leaves the window open")
closeAll()
local multi = char("u-multi", "Multi", 1, { cls("ftr", 2), cls("art", 1) })
entities.ClientControl = { multi }; entities.CCLevelUpDefinition = { lu(multi, "ftr") }
screen(levelPage("u-multi")); settle()
expect(BA.Current.build == nil and BA.UI.window.Open ~= true, "Fighter with Artificer levels: no build, no window")
closeAll()
-- looking at the Artificer in a Fighter's level-up does not take the plan away
local plain = char("u-plain", "Plain", 1, { cls("ftr", 2) })
entities.ClientControl = { plain }; entities.CCLevelUpDefinition = { lu(plain, "art") }
screen(levelPage("u-plain")); settle()
expect(BA.Current.build ~= nil and BA.UI.window.Open == true, "Fighter looking at the Artificer: the Fighter's plan stays")
closeAll()
end
-- character creation: the window follows the class under the cursor
local function creation(guid)
  entities.CCCharacterDefinition = { { CCCharacterDefinition = { Definition = { Name = "Tav", Abilities = { 0, 0, 6, 7, 0, 7, 2 },
    Definition = { Race = "human", Subrace = "", Origin = "tav" },
    LevelUpData = { Class = guid, SubClass = "", Upgrades = { AbilityBonuses = {} } } } } } }
end
choices({})
entities.ClientControl = nil
creation("art"); screen(page("CharacterCreation")); settle()
expect(BA.Current.build == nil and BA.UI.window.Open ~= true, "new Artificer: no window")
creation("pal"); settle()
expect(BA.Current.build ~= nil and BA.UI.window.Open == true, "switched to Paladin: the window opens")
creation("art"); settle()
expect(BA.UI.window.Open ~= true and pal.Text == "Paladin", "back to Artificer: window and stars go")
-- opened by hand it stays, and the build picked there survives the switch to the class it asks for
key(nil); settle()
expect(pick("oathbreaker"), "new Artificer: a build can be picked"); settle()
creation("pal"); settle()
expect(BA.Current.build and BA.Current.build.id == "oathbreaker" and BA.UI.window.Open == true,
  "the hand-picked build stays after switching to its class: " .. tostring(BA.Current.build and BA.Current.build.id))
-- typing the final name keeps the pick; the old name is free again
entities.CCCharacterDefinition[1].CCCharacterDefinition.Definition.Name = "Bob"; settle()
expect(BA.Current.build.id == "oathbreaker", "renamed during creation: the pick comes along: " .. tostring(BA.Current.build.id))
expect(BA.Settings.Choices["generic|tav"] == nil, "renamed during creation: nothing is left under the old name")
closeAll(); follow(char("u-bob", "Bob", 1, { cls("pal", 1) }))
expect(BA.Current.build.id == "oathbreaker", "the finished character has the build picked in creation")
entities.ClientControl = nil
-- closed by the player it stays closed while classes are browsed, until the next screen
creation("pal"); screen(page("CharacterCreation")); settle()
expect(BA.UI.window.Open == true, "creation: opens by itself")
key(nil); creation("art"); settle(); creation("pal"); settle()
expect(BA.UI.window.Open ~= true, "closed by the player: browsing past the Artificer does not open it again")
closeAll(); creation("pal"); screen(page("CharacterCreation")); settle()
expect(BA.UI.window.Open == true, "the next creation screen opens it again")
closeAll()

-- whom a pick without a UUID belongs to: one made in creation the new (level 1) character, an old one an older character
do
local function create(name, id)
  creation("pal"); entities.CCCharacterDefinition[1].CCCharacterDefinition.Definition.Name = name
  screen(page("CharacterCreation")); settle()
  if id then expect(pick(id), name .. " picks " .. id .. " in creation"); settle() end
end
choices({ ["generic|tav"] = "throwzerker" })
create("Tav")
expect(BA.Current.build.id == "sorcadin", "creation: an old pick for the name is not suggested: " .. BA.Current.build.id)
closeAll(); follow(char("u-new", "Tav", 1, { cls("pal", 1) }))
expect(BA.Current.build.id == "sorcadin", "a new Tav does not take an older Tav's pick: " .. BA.Current.build.id)
follow(char("u-old", "Tav", 1, { cls("ftr", 5, "bmsub") }))
expect(BA.Current.build.id == "throwzerker", "the older Tav still gets its pick after that: " .. BA.Current.build.id)
choices({}); entities.ClientControl = nil
create("Tav", "oathbreaker"); closeAll(); follow(char("u-old2", "Tav", 1, { cls("pal", 6, "ven") }))
expect(BA.Current.build.id == "sorcadin", "creation left, an older Tav loaded: it does not get that pick: " .. BA.Current.build.id)
-- origins keep their UUID in every campaign: the new campaign's pick replaces the old one
local function karlach(level)
  local k = char("u-karlach", "Karlach", 1, { cls("pal", level) }); k.Origin = { Origin = "Karlach" }; return k
end
static.Origin.ka = { Name = "Karlach" }
choices({ ["u-karlach"] = "throwzerker", ["karlach|karlach"] = "throwzerker" }); BA.Settings.NamedBy = { ["karlach|karlach"] = "u-karlach" }
creation("pal")
local kd = entities.CCCharacterDefinition[1].CCCharacterDefinition.Definition; kd.Name, kd.Definition.Origin = "Karlach", "ka"
screen(page("CharacterCreation")); settle()
expect(pick("giants"), "Karlach picks giants in creation"); settle()
closeAll(); follow(karlach(1))
expect(BA.Current.build.id == "giants", "a new campaign's Karlach follows the build picked in creation: " .. BA.Current.build.id)
entities.ClientControl = nil; closeAll()
end

-- two players create (or respec) at once: the open page's class, race and origin tell whose definition it is
do
choices({})
local function cdef(name, guid, race)
  return { CCCharacterDefinition = { Definition = { Name = name, Abilities = { 0, 0, 6, 7, 0, 7, 2 },
    Definition = { Race = race or "human", Subrace = "", Origin = "tav" },
    LevelUpData = { Class = guid, SubClass = "", Upgrades = { AbilityBonuses = {} } } } } }
end
local function ccPage(class, race)
  return page("CharacterCreation", { Type = "gui::DCCharacterCreation", SelectedClass = { IDString = class },
    SelectedRace = { IDString = race or "Human" }, SelectedOrigin = { IDString = "Generic" } })
end
local theirs, mine = cdef("Tav", "ftr"), cdef("Tav", "pal")
entities.CCCharacterDefinition = { theirs, mine }
screen(ccPage("Paladin")); settle()
expect(BA.Current.ctx.pendingClass.name == "Paladin", "two creations: the open page's class: " .. BA.Current.ctx.pendingClass.name)
entities.CCCharacterDefinition = { mine, theirs }; settle()
expect(BA.Current.ctx.pendingClass.name == "Paladin", "two creations, other order: still the own one")
-- the page shows a new class a moment before the definition does, and it is the other player's class
screen(ccPage("Fighter")); tick(); tick()
expect(BA.Current.ctx.pendingClass.name == "Paladin", "two creations: no jump to the other player for a moment")
mine.CCCharacterDefinition.Definition.LevelUpData.Class = "ftr"; settle(); settle()
mine.CCCharacterDefinition.Definition.LevelUpData.Class = "clr"; screen(ccPage("Cleric")); settle()
expect(BA.Current.ctx.pendingClass.name == "Cleric", "two creations: both were Fighters, then the own one is a Cleric")
closeAll()
local function rdef(guid)
  return { CCRespecDefinition = { Definition = { Name = "Tav", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
    Definition = { Race = "human", Subrace = "", Origin = "tav" },
    LevelUpData = { Class = guid, SubClass = "", Upgrades = { AbilityBonuses = {} } } } } }
end
-- one player creates while the other respecs: the page open here decides which of the two counts
local host = char("u-host", "Tav", 2, { cls("ftr", 5) })
entities.ClientControl = { host }
entities.CCCharacterDefinition, entities.CCRespecDefinition = { cdef("Newbie", "pal") }, { rdef("clr") }
screen(ccPage("Paladin")); settle()
expect(BA.Current.ctx.mode == "Character Creation", "own creation, the other player's respec: " .. BA.Current.ctx.mode)
screen(page("CharacterRespec")); settle()
expect(BA.Current.ctx.mode == "Respec", "own respec, the other player's creation: " .. BA.Current.ctx.mode)
closeAll()
entities.CCRespecDefinition = { rdef("clr") }
entities.CCFullRespecDefinition = { { CCFullRespecDefinition = { Definition = { Name = "Mine", Abilities = { 0, 10, 13, 14, 10, 17, 8 },
  Definition = { Race = "human", Subrace = "", Origin = "tav" }, LevelUpData = { { Class = "pal", SubClass = "" } } } } } }
screen(page("CharacterFullRespec")); settle()
expect(BA.Current.ctx.name == "Mine", "own full respec, the other player's respec: " .. tostring(BA.Current.ctx.name))
entities.CCFullRespecDefinition = nil
closeAll()
entities.ClientControl = { tavB }
local r1, r2 = rdef("ftr"), rdef("pal")
entities.CCRespecDefinition = { r1, r2 }
screen(page("CharacterRespec")); settle()
local seen = BA.Current.ctx.pendingClass.name
for _ = 1, 4 do
  entities.CCRespecDefinition = { entities.CCRespecDefinition[2], entities.CCRespecDefinition[1] }
  tick()
  expect(BA.Current.ctx.pendingClass.name == seen, "two respecs of one name, page unreadable: no switching back and forth")
end
closeAll()
end
for _, c in ipairs({ "Barbarian", "Bard", "Cleric", "Druid", "Fighter", "Monk", "Paladin", "Ranger", "Rogue", "Sorcerer",
                     "Warlock", "Wizard" }) do
  expect(BA.UnusedClass({ classes = { { name = c, display = c, level = 1 } } }) == nil, c .. " has builds")
end

-- the hotkey alone: with Alt, Ctrl, Shift or the Windows key it belongs to another mod; lock keys do not count
local function mods(s) return setmetatable({}, { __tostring = function() return "SDLKeyModifier(" .. s .. ")" end }) end
entities.ClientControl = { own }; settle()
BA.UI.window.Open = false
for _, m in ipairs({ "LAlt", "RAlt", "LCtrl", "RCtrl", "LShift", "RShift", "LGui", "RGui", "LAlt,Num" }) do
  key(mods(m)); expect(BA.UI.window.Open ~= true, m .. " + F7 does not open the window")
  BA.UI.window.Open = false
end
for _, m in ipairs({ "", "Num", "Caps,Num", "Scroll" }) do
  key(mods(m)); expect(BA.UI.window.Open == true, "F7 with [" .. m .. "] opens the window")
  BA.UI.window.Open = false
end
-- a hotkey that is a modifier key itself names that modifier in its own event
BA.Settings.Hotkey = "RCTRL"
key(mods("RCtrl,Num"), "RCTRL"); expect(BA.UI.window.Open == true, "Right Ctrl as the hotkey opens the window")
BA.UI.window.Open = false
key(mods("LAlt,RCtrl"), "RCTRL"); expect(BA.UI.window.Open ~= true, "Alt + Right Ctrl as the hotkey does not")
BA.Settings.Hotkey = "F7"
choices(saved)
entities.ClientControl = nil
closeAll()
end

-- 7) every build has 12 levels, valid abilities (27 point buy) and classes
local cost = { [8] = 0, [9] = 1, [10] = 2, [11] = 3, [12] = 4, [13] = 5, [14] = 7, [15] = 9 }
for _, b in ipairs(BA.Builds) do
  local pts = 0
  for _, a in ipairs(BA.ABILITIES) do pts = pts + (cost[b.base[a]] or 99) end
  expect(#b.levels == 12 and pts == 27 and b.levels[1].cls == b.start, b.id .. " (12 levels, 27 pts=" .. pts .. ", starts " .. b.start .. ")")
  for _, lv in ipairs(b.levels) do
    local known = false
    for _, c in ipairs(b.classes) do if c == lv.cls then known = true end end
    if not known then expect(false, b.id .. " level uses undeclared class " .. lv.cls) end
  end
end
for k, o in pairs(BA.Origins) do for _, id in ipairs(o.builds) do expect(BA.BuildById[id] ~= nil, "origin " .. k .. " -> " .. id) end end

print(fails == 0 and "\nALL TESTS PASSED" or ("\n" .. fails .. " FAILURES"))
return fails
