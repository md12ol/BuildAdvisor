"""Runs the offline tests with an embedded Lua (pip install lupa).

  python tools/run_tests.py            tools/mock_test.lua, the UI-thread gate (tools/ui_gate_test.lua) and the
                                       meta.lsx Description check
  python tools/run_tests.py --mutate   the gate with its guard removed, the mock test on a patched copy of the mod's
                                       Lua and broken descriptions: must go red
"""
import html
import os
import re
import shutil
import sys
import tempfile

import lupa

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__))).replace("\\", "/")


def lua_file(name):
    with open(os.path.join(root, "tools", name), encoding="utf-8") as f:
        return f.read()


# Loot Advisor's mod Lua in the sibling checkout: the gear test reads its real sets through its api. CI always checks
# the sibling out; a local run without it skips that part and says so.
LA_LUA = os.path.join(os.path.dirname(root), "LootAdvisor", "LootAdvisor", "Mods", "LootAdvisor", "ScriptExtender",
                      "Lua").replace("\\", "/")


def mock_test(mod_root=None, quiet=False):
    lua = lupa.LuaRuntime()
    if quiet:
        lua.execute("print = function() end")
    src = lua_file("mock_test.lua").replace("local ROOT = ...", 'local ROOT = "%s"' % (mod_root or root))
    if os.path.isfile(os.path.join(LA_LUA, "Shared", "Api.lua")):
        src = src.replace("local LA_LUA = nil", 'local LA_LUA = "%s/"' % LA_LUA)
    elif os.environ.get("CI"):
        raise SystemExit(f"Loot Advisor sibling checkout missing (with its Shared/Api.lua): {LA_LUA}")
    elif not quiet:
        print(f"note: no Loot Advisor sibling with Shared/Api.lua at {LA_LUA}; its real gear data is not checked")
    return lua.execute(src)


LUA_REL = ("BuildAdvisor", "Mods", "BuildAdvisor", "ScriptExtender", "Lua")


def mock_failures(patches):
    """tools/mock_test.lua on a copy of the mod's Lua with the patches applied; returns its failure count."""
    tmp = tempfile.mkdtemp(prefix="ba_mut_")
    try:
        lua_dir = os.path.join(tmp, *LUA_REL)
        shutil.copytree(os.path.join(root, *LUA_REL), lua_dir)
        for name, subs in patches.items():
            path = next(os.path.join(d, name) for d, _, fs in os.walk(lua_dir) if name in fs)
            src = open(path, encoding="utf-8", newline="").read()
            for old, new in subs:
                if old not in src:
                    raise RuntimeError(f"mutation target not found in {name}: {old[:60]}")
                src = src.replace(old, new)
            open(path, "w", encoding="utf-8", newline="").write(src)
        return mock_test(tmp.replace("\\", "/"), quiet=True)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# game widgets the advisor window steps aside for (x:Name of the XAML page): the pause menu, the message box
# (MessageBox.xaml: confirmations such as the respec warning) and its controller version
MENU_WIDGETS = [("GameMenu", "pause menu"), ("Dialog_box", "message box"), ("MessageBox_c", "controller message box")]


def gate(defer, unsafe, patches, menu=None):
    lua = lupa.LuaRuntime()
    fn = lua.eval("function(...) return load(...) end")(lua_file("ui_gate_test.lua"), "@ui_gate_test.lua")
    lua_patches = lua.table_from({k: lua.table_from([lua.table_from(p) for p in v]) for k, v in patches.items()})
    return fn(root, defer, unsafe, lua_patches, menu)


def gate_failures(patches=None):
    """Old Script Extender: the tree is never touched, one log line names v33, the advisor window still renders.
    Ext.UI.Defer present: every touch is inside the deferred callback and the walk reaches the menu labels.
    Old Script Extender with UnsafeUiOnOldSE: the walk runs.
    The game's pause menu or a message box (a confirmation) open (Ext.UI.Defer present): the window is closed under
    it, the hotkey there does not open it, and it comes back when it closes; old Script Extender: the menu is not
    looked for (no touches)."""
    patches = patches or {}
    fails = []
    r = gate(False, False, patches)
    if r.touches != 0:
        fails.append(f"no Ext.UI.Defer: the UI tree was touched {r.touches} times (must be 0)")
    notes = [p for p in r.prints.values() if "v33" in p]
    if len(notes) != 1:
        fails.append(f"no Ext.UI.Defer: {len(notes)} log lines name Script Extender v33 (want exactly 1)")
    if r.renders == 0:
        fails.append("no Ext.UI.Defer: the advisor window never rendered")
    r = gate(True, False, patches)
    if r.outside != 0:
        fails.append(f"Ext.UI.Defer present: {r.outside} UI tree touches outside the deferred callback (must be 0)")
    if r.labels == 0:
        fails.append("Ext.UI.Defer present: the highlighter never reached a menu label")
    r = gate(False, True, patches)
    if r.labels == 0:
        fails.append("no Ext.UI.Defer, UnsafeUiOnOldSE = true: the highlighter never reached a menu label")
    ticks = r.ticks
    for widget, what in MENU_WIDGETS:
        r = gate(True, False, patches, menu=widget)
        if r.outside != 0:
            fails.append(f"{what}: {r.outside} UI tree touches outside the deferred callback (must be 0)")
        if not r.openBefore:
            fails.append(f"{what}: the advisor window was not open before it (nothing checked)")
        if not r.hiddenInMenu:
            fails.append(f"{what} open: the advisor window stays drawn over it")
        if r.openAfterKeys:
            fails.append(f"{what} open: the hotkey opened the window over it")
        if not r.reopened:
            fails.append(f"{what} closed: the advisor window did not come back")
    r = gate(False, False, patches, menu="GameMenu")
    if r.touches != 0:
        fails.append(f"no Ext.UI.Defer, pause menu open: the UI tree was touched {r.touches} times (must be 0)")
    return fails, ticks


META_DESCRIPTION_MAX = 250   # Larian's Toolkit (mod.io publishing) caps the mod description at 250 characters


def meta_description():
    with open(os.path.join(root, "BuildAdvisor", "Mods", "BuildAdvisor", "meta.lsx"), encoding="utf-8") as f:
        m = re.search(r'id="Description" type="LSString" value="([^"]*)"', f.read())
    return html.unescape(m.group(1)) if m else ""


def description_failures(text):
    """meta.lsx Description fits the Toolkit's 250 characters and names Script Extender."""
    fails = []
    if not text:
        fails.append("meta.lsx has no Description")
    if len(text) > META_DESCRIPTION_MAX:
        fails.append(f"meta.lsx Description is {len(text)} characters (the Toolkit keeps {META_DESCRIPTION_MAX})")
    if "Script Extender" not in text:
        fails.append("meta.lsx Description does not say it needs Script Extender")
    return fails


# tools/mock_test.lua must report failures with these
MOCK_MUTATIONS = [
    ("Advisor.lua: a level-up rings only that level's picks (earlier prepared spells plain on Prepare Spells)",
     {"Advisor.lua": [('if ctx.mode == "Level Up" then', 'if false then')]}),
    ("Highlighter.lua: a long point-buy bracket keeps the full name (runs under the row's - button)",
     {"Highlighter.lua": [("if #t > ABILITY_TEXT_MAX and ABILITY_KEY[name] then", "if false then")]}),
    ("Highlighter.lua: a row under the game's short name is not found again (never updated or restored)",
     {"Highlighter.lua": [("bare == BA.Norm(name) or bare == BA.Norm(ABILITY_KEY[name] or name)",
                           "bare == BA.Norm(name)")]}),
    ("Highlighter.lua: a loca handle with its version (h...;1) is looked up as is (Bless not ringed)",
     {"Highlighter.lua": [('local t = try(Ext.Loca.GetTranslatedString, (h:gsub(";.*$", "")))',
                           "local t = try(Ext.Loca.GetTranslatedString, h)")]}),
    ("Highlighter.lua: spell icons only read the list item (replacement slots, unreadable items not ringed)",
     {"Highlighter.lua": [("local vm = iconOwnSpell(border)", "local vm = nil")]}),
    ("Highlighter.lua: a rebuilt list item at an address read empty before waits for the retry pass",
     {"Highlighter.lua": [("unreadableDC[key] ~= shape or ", "")]}),
    ("Highlighter.lua: a spell id without stats names nothing (Guiding Bolt not ringed)",
     {"Highlighter.lua": [("        add(idStem(v))", "        add(nil)")]}),
    ("Highlighter.lua: a container variant does not name its container",
     {"Highlighter.lua": [("          add(statEntry(e.container) and statEntry(e.container).name)", "")]}),
    ("Window.lua: an origin's own background named to everyone on that build",
     {"Window.lua": [("if b.bgOwner and BA.OriginKey(ctx) == BA.Norm(b.bgOwner) then", "if b.bgOwner then")]}),
    ("Advisor.lua: the planned point buy matches whatever abilities got the racial bonus",
     {"Advisor.lua": [("local racialKnown = ctx.racial ~= nil and next(ctx.racial) ~= nil", "local racialKnown = false")]}),
    ("Window.lua: the class's skills repeated next to the full skills line",
     {"Window.lua": [('if not (creation and p:find("^Skills:")) then', "if true then")]}),
    ("Window.lua: a locked race shown as the build's whole race list",
     {"Window.lua": [("if BA.RaceLocked(ctx) and ctx.race then", "if false then")]}),
    ("Window.lua: choices off the plan get no row of their own",
     {"Window.lua": [("for _, chk in ipairs(fix) do", "for _, chk in ipairs({}) do")]}),
    ("Window.lua: the window is not docked beside the game's left panel in the menus",
     {"Window.lua": [("BA.UI.Place(BA.IsCreationMode(ctx))", "BA.UI.Place(false)")]}),
    ("Window.lua: the dock ignores the panel's top",
     {"Window.lua": [("return { left, PANEL_TOP * s }", "return { left, 0 }")]}),
    ("Window.lua: the player's move is not noticed (window put back)",
     {"Window.lua": [("elseif p.seen then", "elseif false then")]}),
    ("Gear.lua: Loot Advisor's sets read while the mod is not loaded",
     {"Gear.lua": [("  if not try(function() return Ext.Mod.IsModLoaded(BA.Gear.LA_UUID) end) then return nil end",
                    "")]}),
    ("Gear.lua: the sets asked for without the character's origin",
     {"Gear.lua": [("try(api.GearSets, BA.OriginKey(ctx), build.id, BA.Gear.SETS)",
                    "try(api.GearSets, nil, build.id, BA.Gear.SETS)")]}),
    ("Gear.lua: owned items not marked",
     {"Gear.lua": [('if it.owned then s = s .. " (you have it)"', 'if false then s = s .. " (you have it)"')]}),
    ("Gear.lua: no spoiler note above the sets",
     {"Gear.lua": [("out.header = BA.Gear.SPOILER", "")]}),
    ("Window.lua: the gear set sections not drawn",
     {"Window.lua": [("for _, set in ipairs(gear.sets) do", "for _, set in ipairs({}) do")]}),
    ("Window.lua: the line pointing to Loot Advisor not drawn",
     {"Window.lua": [("text(c, gear.ref, GREY)", "")]}),
    ("Detect.lua: every player's character counts as this player's",
     {"Detect.lua": [("return id == LOCAL_USER", "return true")]}),
    ("Detect.lua: the character the level-up page names is not used",
     {"Detect.lua": [("if pageOpen and screen.uuid then", "if false then")]}),
    ("Detect.lua: a level-up with an unreadable owner shows without a page on this screen",
     {"Detect.lua": [("(pageOpen or screen == nil)", "true")]}),
    ("Detect.lua: the owner is not asked (the own level-up needs a readable page)",
     {"Detect.lua": [("if mine then pick = pick or e end", "")]}),
    ("Highlighter.lua: the pages of a controller are not recognised",
     {"Highlighter.lua": [('CharacterLevelUp_c = "levelup",', ""), ('CharacterRespec_c = "creation",', "")]}),
    ("Highlighter.lua: a page gone from the tree under the pause menu ends the respec",
     {"Highlighter.lua": [("elseif open then return", "elseif false then return")]}),
    ("Main.lua: one saved build for every character of a name",
     {"Main.lua": [("local e = entry(ctx.uuid or named)", "local e = entry(named)")]}),
    ("Main.lua: builds saved under origin|name are forgotten",
     {"Main.lua": [("not e.Fresh and (level <= 1 or own ~= nil)", "not e.Fresh")]}),
    ("Main.lua: a character without a pick takes over another one's of the same name",
     {"Main.lua": [("if e.Choices == nil or e.NamedBy ~= nil then return end", "if e.Choices == nil then return end")]}),
    ("Main.lua: a new character takes an older one's pick of the same name",
     {"Main.lua": [("(level <= 1 or own ~= nil)", "(own ~= nil)")]}),
    ("Main.lua: an older character takes a pick made in creation",
     {"Main.lua": [("if e.Fresh and level > 1 or", "if")]}),
    ("Main.lua: an old pick for the name is followed in creation",
     {"Main.lua": [('if ctx.mode == "Character Creation" and not e.Fresh then return nil end', "")]}),
    ("Detect.lua: another player's respec hides the own creation",
     {"Detect.lua": [("local first = BA.HL.screen and BA.HL.screen.component", "local first = nil")]}),
    ("Main.lua: a pick does not follow the name typed in creation",
     {"Main.lua": [("  followRename(ctx)", "")]}),
    ("Main.lua: two characters that differ only in their UUID share a window",
     {"Main.lua": [("ctx.mode, ctx.uuid, ctx.level", "ctx.mode, ctx.level")]}),
    ("Main.lua: a window opened by hand goes when the class has no build",
     {"Main.lua": [("(not creation or BA.UI.autoOpened)", "true")]}),
    ("Main.lua: a window the player closed comes back while browsing classes",
     {"Main.lua": [("BA.Settings.AutoOpen and not BA.UI.userClosed", "BA.Settings.AutoOpen")]}),
    ("Detect.lua: two creations at once: the open page is not asked",
     {"Detect.lua": [("sameName(class.name, page.class)", "false")]}),
    ("Detect.lua: two creations at once: a passing mismatch switches at once",
     {"Detect.lua": [("local SWITCH_AFTER = 3", "local SWITCH_AFTER = 1")]}),
    ("Main.lua: an older pick for the name brings the recommendations back to a modded class",
     {"Main.lua": [("if BA.UnusedClass(ctx) and not e.ByHand then return nil end", "")]}),
    ("Main.lua: the window opens by itself for a class no build uses",
     {"Main.lua": [("local advising = creation and analysis ~= nil", "local advising = creation")]}),
    ("Advisor.lua: a class no build uses gets the first build recommended",
     {"Advisor.lua": [("local unused = BA.UnusedClass(ctx)", "local unused = nil")]}),
    ("Main.lua: the hotkey works with Alt, Ctrl or Shift held",
     {"Main.lua": [(" and not modifierHeld(e) then", " then")]}),
]

DESCRIPTION_MUTATIONS = [
    ("meta.lsx Description over the Toolkit's 250 characters", lambda d: d + " " + "x" * META_DESCRIPTION_MAX),
    ("meta.lsx Description without the Script Extender line", lambda d: d.replace("Script Extender", "")),
]

MUTATIONS = [
    ("Highlighter.lua BA.HL.Run: no Ext.UI.Defer -> runs the UI code anyway (gate removed)",
     {"Highlighter.lua": [("if BA.Settings and BA.Settings.UnsafeUiOnOldSE == true then", "if true then")]}),
    ("Highlighter.lua BA.HL.Run: Ext.UI.Defer present but the code runs straight from the tick",
     {"Highlighter.lua": [("defer(function() pcall(fn) end)", "pcall(fn)")]}),
    ("Main.lua: the highlight pass called straight from the tick again",
     {"Main.lua": [("BA.HL.Run(function()", "pcall(function()")]}),
    ("Highlighter.lua: the pause menu widget is not recognised",
     {"Highlighter.lua": [("BA.HL.PAUSE_WIDGETS = { GameMenu = true,", "BA.HL.PAUSE_WIDGETS = { GameMenuX = true,")]}),
    ("Highlighter.lua: the game's message box is not recognised",
     {"Highlighter.lua": [("Dialog_box = true, MessageBox_c = true }", "MessageBox_c = true }")]}),
    ("Highlighter.lua: the controller message box is not recognised",
     {"Highlighter.lua": [("Dialog_box = true, MessageBox_c = true }", "Dialog_box = true }")]}),
    ("Main.lua: the pause menu read straight from the tick",
     {"Main.lua": [("BA.HL.Run(BA.HL.CheckMenu)", "pcall(BA.HL.CheckMenu)")]}),
    ("Window.lua: the window is not reopened after the pause menu",
     {"Window.lua": [("  elseif BA.UI.reopen then", "  elseif false then")]}),
    ("Window.lua: the hotkey opens the window over the pause menu",
     {"Window.lua": [("  if BA.UI.menuHidden then", "  if false then")]}),
]


def main():
    if "--mutate" in sys.argv:
        bad = 0
        for desc, patches in MUTATIONS:
            fails, _ = gate_failures(patches)
            ok = bool(fails)
            bad += not ok
            print(f"[{'OK' if ok else 'BAD'}] {desc}\n      " + ("; ".join(fails[:2]) if fails else "still green"))
        for desc, patches in MOCK_MUTATIONS:
            n = mock_failures(patches)
            bad += not n
            print(f"[{'OK' if n else 'BAD'}] {desc}\n      " + (f"mock test: {n} failures" if n else "still green"))
        for desc, break_it in DESCRIPTION_MUTATIONS:
            fails = description_failures(break_it(meta_description()))
            ok = bool(fails)
            bad += not ok
            print(f"[{'OK' if ok else 'BAD'}] {desc}\n      " + ("; ".join(fails[:2]) if fails else "still green"))
        total = len(MUTATIONS) + len(MOCK_MUTATIONS) + len(DESCRIPTION_MUTATIONS)
        print(f"\n{total - bad}/{total} mutations went red")
        return 1 if bad or not MUTATIONS else 0
    failed = bool(mock_test())
    fails, ticks = gate_failures()
    for f in fails:
        print("FAIL: " + f)
    print(f"UI-thread gate: {4 + len(MENU_WIDGETS)} scenarios x {ticks} ticks, {len(fails)} failures")
    desc = meta_description()
    desc_fails = description_failures(desc)
    for f in desc_fails:
        print("FAIL: " + f)
    print(f"meta.lsx Description: {len(desc)} characters, {len(desc_fails)} failures")
    return 1 if failed or fails or desc_fails or ticks == 0 else 0


if __name__ == "__main__":
    raise SystemExit(main())
