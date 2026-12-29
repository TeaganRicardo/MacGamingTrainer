"""Native modal actions run on a game thread, and faults cross the shipped native callbacks and asynchronous action ledger."""

import subprocess
import tempfile
from pathlib import Path

from fixtures.reroll_base import HARNESS
from fixtures.reroll_nemesis import NEMESIS_CASES
from fixtures.reroll_selene import SELENE_CASES
from fixtures.reroll_store_panels import STORE_STUBS

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
LUA = require_lua52("native operation outcome classification")


BASE = HARNESS[:HARNESS.index("assert(CurrentRun.NumRerolls == 10)")]
SELENE = SELENE_CASES[:SELENE_CASES.index("M.dispatch('set_feature'")]

ASSERT_UNKNOWN = r'''
local observed = M.dispatch('status', { includeCatalogs = false })
assert(observed.runtimeOutcomeUnknown == true, 'post-native failure lost terminal trust evidence')
local ok, message = pcall(M.dispatch, 'set_rerolls', { amount = 77, requestId = 'later' })
assert(not ok and tostring(message):find('MGT_OUTCOME_UNKNOWN', 1, true),
  'post-native failure admitted another mutation')
'''

cases = {}
cases['cleanup_after_unrelated_fault_in_open_menu'] = (
    BASE
    + r'''
M.dispatch('set_feature', { feature = 'forceEnableRerolls', value = true })
local source = { Name = 'MacGamingTrainerSpecial_Arachne', ObjectId = -1, BlockReroll = false,
  UpgradeOptions = { copy(basePool[1]), copy(basePool[2]), copy(basePool[3]) } }
local screen = OpenUpgradeChoiceMenu(source)
local button = screen.Components.RerollButton
assert(button.Visible and button.RerollFunctionName == 'MacGamingTrainerForceRerollChoice')
ShowRerollUI = function() error('unrelated presentation fault') end
local ok, message = pcall(M.dispatch, 'set_rerolls', { amount = 7, requestId = 'counter' })
assert(not ok and tostring(message):find('MGT_OUTCOME_UNKNOWN', 1, true))
local writes = 0
SetAlpha = function() writes = writes + 1 end
assert(M.dispatch('cleanup', { includeCatalogs = false }).runtimeOutcomeUnknown)
assert(not button.Visible and not button.OnPressedFunctionName and not button.RerollFunctionName)
assert(not MacGamingTrainerForceRerollChoice and not M.guardWrapper and not next(M.hooks))
assert(writes == 0 and source.BlockReroll == false, 'cleanup mutated native UI or lost the original owner flag')
'''
    + ASSERT_UNKNOWN
)
cases['rollback_owner_changed'] = (
    BASE
    + r'''
M.dispatch('set_feature', { feature = 'forceEnableRerolls', value = true })
local source = copy(EnemyData.NPC_Artemis_Field_01)
source.Name, source.ObjectId = 'MacGamingTrainerSpecial_Artemis', -1
source.UpgradeOptions = { copy(basePool[1]), copy(basePool[2]), copy(basePool[3]) }
local screen = OpenUpgradeChoiceMenu(source)
local originalRun = CurrentRun
local replacementRun = copy(CurrentRun)
replacementRun.NumRerolls = 77
SetTraitsOnLoot = function(loot)
  CurrentRun = replacementRun
  loot.UpgradeOptions = {}
end
AttemptPanelReroll(screen, screen.Components.RerollButton)
assert(originalRun.NumRerolls == 9, 'native spend did not reach original owner')
assert(replacementRun.NumRerolls == 77, 'rollback refunded a replacement run')
'''
    + ASSERT_UNKNOWN
)
# AttemptPanelReroll itself is a game-owned yielding coroutine in 1.143476.
# Protect only the Trainer callback entered after native spend; the focused
# callback-stage cases below still require terminal unknown on unproven faults.
for stage, fault in {
    "candidates": "RemoveRandomValue = function() error('candidate generation fault') end",
    "clear": "local original = DestroyBoonLootButtons; DestroyBoonLootButtons = function(...) original(...); error('clear fault') end",
    "rebuild": "CreateBoonLootButtons = function() error('rebuild fault') end",
}.items():
    cases["upgrade_" + stage] = (
        BASE
        + r'''
M.dispatch('set_feature', { feature = 'forceEnableRerolls', value = true })
local source = { Name = 'MacGamingTrainerSpecial_Arachne', ObjectId = -1,
  UpgradeOptions = { copy(basePool[1]), copy(basePool[2]), copy(basePool[3]) } }
local screen = OpenUpgradeChoiceMenu(source)
'''
        + fault
        + r'''
AttemptPanelReroll(screen, screen.Components.RerollButton)
local observed = M.dispatch('status', { includeCatalogs = false })
assert(not observed.activeFeatures.forceEnableRerolls, 'uncertain reroll still reported active')
assert(observed.featureErrors.forceEnableRerolls, 'uncertain reroll has no visible error')
assert(CurrentRun.NumRerolls == 9, 'unexpected fault guessed a refund')
'''
        + ASSERT_UNKNOWN
    )

for stage, fault in {
    "candidates": "RemoveRandomValue = function() error('spell generation fault') end",
    "clear": "Destroy = function() error('spell clear fault') end",
    "rebuild": "CreateSpellButtons = function() error('spell rebuild fault') end",
}.items():
    cases["selene_" + stage] = (
        BASE
        + SELENE
        + r'''
M.dispatch('set_feature', { feature = 'forceEnableRerolls', value = true })
SessionMapState.SelectedSpells = { 'SpellA', 'SpellB', 'SpellC' }
local screen = OpenSpellScreen({ Name = 'SpellDrop', ObjectId = 501 })
'''
        + fault
        + r'''
AttemptPanelReroll(screen, screen.Components.RerollButton)
'''
        + ASSERT_UNKNOWN
    )

for stage, fault in {
    "candidates": "FillInShopOptions = function() error('shop candidate fault') end",
    "owner": "UpdateStoreOptionsDictionary = function() error('shop owner fault') end",
    "rebuild": "CreateSurfaceShopButtons = function() error('shop rebuild fault') end",
}.items():
    cases["surface_" + stage] = (
        BASE.replace("dofile(assert(arg[1]));", STORE_STUBS + "\ndofile(assert(arg[1]));")
        + r'''
M.dispatch('set_feature', { feature = 'forceEnableRerolls', value = true })
local screen = { Name = 'SurfaceShop', Components = { ActionBar = { Id = 999 } }, KeepOpen = true }
ActiveScreens.SurfaceShop = screen
CreateSurfaceShopButtons(screen)
'''
        + fault
        + r'''
AttemptPanelReroll(screen, screen.Components.RerollButton)
'''
        + ASSERT_UNKNOWN
    )

ASYNC = r'''
local pending
thread = function(fn) pending = fn end
HandleScreenInput = function() end
AreScreensActive = function() return false end
ShowRerollUI = function() end
for _, name in ipairs({ 'AltAspectRatioFramesHide', 'OnScreenCloseStarted', 'SetAnimation',
  'UseableOff', 'CloseScreen', 'GetAllIds', 'OnScreenCloseFinished', 'ShowCombatUI',
  'SetPlayerVulnerable', 'SetupCostume' }) do _G[name] = function() end end
ScreenData.SellTraits = { ComponentData = { ActionBar = { Children = {
  CloseButton = { Data = {} } } } } }
local committed = false
local function registeredSellScreen()
  local screen = DeepCopyTable(ScreenData.SellTraits)
  screen.Name, screen.KeepOpen = 'SellTraits', true
  ActiveScreens.SellTraits = screen
  return screen
end
local function registeredChoiceScreen(source)
  local screen = { Name = 'UpgradeChoice', Source = source, KeepOpen = true }
  ScreenAnchors.ChoiceScreen = screen
  ActiveScreens.UpgradeChoice = screen
  return screen
end
'''
for command, params, native in (
    ("open_sell_traits", "{}", "OpenSellTraitMenu"),
    ("open_special_choice", "{ source = 'Arachne' }", "OpenUpgradeChoiceMenu"),
):
    cases[command] = (
        BASE
        + ASYNC
        + f'''
{native} = function()
  committed = true
  CurrentRun.Hero.Health = 25
  error('native close fault after commit')
end
local params = {params}; params.requestId = 'modal'
local accepted = M.dispatch('{command}', params)
assert(accepted.actionOutcome == 'accepted')
assert(type(pending) == 'function')
pending()
local observed = M.dispatch('status', {{ includeCatalogs = false }})
assert(committed and CurrentRun.Hero.Health == 25)
assert(observed.lastAction.outcome == 'outcome_unknown', 'committed modal classified as known failure')
'''
        + ASSERT_UNKNOWN
    )
    cases[command + '_stale_owner'] = (
        BASE
        + ASYNC
        + f'''
{native} = function() committed = true end
local params = {params}; params.requestId = 'stale-modal'
assert(M.dispatch('{command}', params).actionOutcome == 'accepted')
CurrentRun = copy(CurrentRun)
pending()
local observed = M.dispatch('status', {{ includeCatalogs = false }})
assert(not committed, 'stale accepted action entered a replacement run')
assert(observed.lastAction.outcome == 'failed', 'pre-native owner refusal was not known')
assert(not observed.runtimeOutcomeUnknown)
'''
    )

# A clean function return does not prove that the requested screen opened.
for command, params, native in (
    ("open_sell_traits", "{}", "OpenSellTraitMenu"),
    ("open_special_choice", "{ source = 'Arachne' }", "OpenUpgradeChoiceMenu"),
):
    cases[command + "_no_screen"] = (
        BASE
        + ASYNC
        + f'''
local nativeCalls = 0
HandleScreenInput = function() error('no screen should reach input') end
{native} = function() nativeCalls = nativeCalls + 1 end
local params = {params}; params.requestId = 'no-screen'
assert(M.dispatch('{command}', params).actionOutcome == 'accepted')
assert(nativeCalls == 0)
pending()
local observed = M.dispatch('status', {{ includeCatalogs = false }})
assert(observed.lastAction.outcome == 'failed',
  'native return without observed screen was incorrectly reported opened')
assert(not observed.runtimeOutcomeUnknown, 'clean no-open return quarantined unrelated mutations')
local duplicate = M.dispatch('{command}', params)
assert(duplicate.duplicate and duplicate.actionOutcome == 'failed' and nativeCalls == 1,
  'duplicate request reopened a known no-op menu')
'''
    )

# Model game-thread yields before readiness and during the menu input loop.
# Use the production resident dispatch, including duplicate and owner gates;
# neither entering the native opener nor unrelated screen input is a receipt.
for command, params, native, register_screen, wrong_source, restore_source, clear_screen in (
    ("open_sell_traits", "{}", "OpenSellTraitMenu", "registeredSellScreen()",
     "screen.MacGamingTrainerOpenRequestId = 'foreign-open'",
     "screen.MacGamingTrainerOpenRequestId = 'watch'", "ActiveScreens.SellTraits = nil"),
    ("open_special_choice", "{ source = 'Arachne' }", "OpenUpgradeChoiceMenu", "registeredChoiceScreen(source)",
     "screen.Source = copy(source)", "screen.Source = source",
     "ScreenAnchors.ChoiceScreen, ActiveScreens.UpgradeChoice = nil, nil"),
):
    for terminal in ("close", "fault", "reset", "same_table_reset"):
        after_open = (
            "error('native close fault after observed open')" if terminal == "fault" else clear_screen
        )
        reset_owner = {
            "reset": "CurrentRun = copy(CurrentRun)",
            "same_table_reset": "CurrentRun.Hero.ObjectId = nil",
        }.get(terminal, "")
        expected = "opened" if terminal == "close" else "outcome_unknown"
        cases[command + "_observed_" + terminal] = (
            BASE
            + ASYNC
            + f'''
local nativeCalls, inputCalls = 0, 0
local originalInput = function()
  inputCalls = inputCalls + 1
  if inputCalls == 3 then coroutine.yield('in input') end
end
HandleScreenInput = originalInput
AreScreensActive = function() return next(ActiveScreens) ~= nil end
{native} = function(source)
  nativeCalls = nativeCalls + 1
  coroutine.yield('before preparation')
  local screen = {register_screen}
  -- A live screen is not this request when another game thread handles it.
  assert(coroutine.resume(coroutine.create(function() HandleScreenInput(screen) end)))
  {wrong_source}
  HandleScreenInput(screen)
  coroutine.yield('ready, before own input')
  {restore_source}
  HandleScreenInput(screen)
  {after_open}
end
local params = {params}; params.requestId = 'watch'
local function observed()
  return M.dispatch('status', {{ includeCatalogs = false }}).lastAction.outcome
end
local function advance(wanted)
  local ok, value = coroutine.resume(running)
  assert(ok and wanted == value, tostring(value))
end
assert(M.dispatch('{command}', params).actionOutcome == 'accepted')
running = coroutine.create(pending)
advance('before preparation')
assert(observed() == 'accepted')
advance('ready, before own input')
assert(observed() == 'accepted', 'unrelated coroutine or source matched owned screen')
advance('in input')
assert(observed() == 'opened', 'observed open was delayed until the menu closed')
assert(M.requests.watch.nativeModalRunning, 'opened action lost its still-live native owner')
local result = M.dispatch('{command}', params)
assert(result.duplicate and result.actionOutcome == 'opened' and nativeCalls == 1,
  'a matching duplicate entered the native modal twice')
{reset_owner}
local retiredReceipt
if '{terminal}' == 'close' then
  local observingInput = HandleScreenInput
  CurrentRun.CurrentRoom = copy(CurrentRun.CurrentRoom)
  assert(observed() == 'opened' and M.requests.watch.nativeModalRunning
    and HandleScreenInput == observingInput, 'unrelated room change retired the current modal owner')
elseif '{terminal}' == 'reset' or '{terminal}' == 'same_table_reset' then
  assert(observed() == 'outcome_unknown', 'lost modal owner was still trusted')
  assert(HandleScreenInput == originalInput, 'owner replacement retained the receipt hook')
  retiredReceipt = M.lastActionReceipt
end
advance(nil)
assert(observed() == '{expected}', 'native modal terminal evidence lost')
if retiredReceipt then assert(M.lastActionReceipt == retiredReceipt, 'late return republished terminal receipt') end
assert(not M.requests.watch.nativeModalRunning, 'finished modal retained its native owner')
assert(HandleScreenInput == originalInput, 'native input hook not restored')
assert(inputCalls == 3 and nativeCalls == 1)
'''
            + (ASSERT_UNKNOWN if terminal != "close" else "")
        )

# The receipt observer and forced Nemesis reroll both consume native screen
# input. A modal must not replace that already-owned handler or remove it on
# terminal cleanup.
NEMESIS = NEMESIS_CASES[:NEMESIS_CASES.index("local enabled =")]
cases["modal_observation_preserves_nemesis_input"] = (
    BASE
    + ASYNC
    + NEMESIS
    + r'''
ScreenData.SellTraits = nil
local nativeInput, choiceInput = HandleScreenInput, 0
local function gameInput(screen, ...)
  if screen.Name == 'UpgradeChoice' then
    choiceInput = choiceInput + 1
    return
  end
  return nativeInput(screen, ...)
end
HandleScreenInput = gameInput
OpenUpgradeChoiceMenu = function(choiceSource)
  HandleScreenInput(registeredChoiceScreen(choiceSource))
  ScreenAnchors.ChoiceScreen, ActiveScreens.UpgradeChoice = nil, nil
end
local settings = { feature = 'forceEnableRerolls', value = true, includeCatalogs = false }
assert(M.dispatch('set_feature', settings).activeFeatures.forceEnableRerolls)
local rerollInput = HandleScreenInput
assert(rerollInput ~= gameInput, 'fixture did not mount the Nemesis input handler')
local params = { source = 'Arachne', requestId = 'alongside-nemesis' }
assert(M.dispatch('open_special_choice', params).actionOutcome == 'accepted')
pending()
local observed = M.dispatch('status', { includeCatalogs = false })
assert(observed.lastAction.outcome == 'opened' and choiceInput == 1)
assert(HandleScreenInput == rerollInput and observed.activeFeatures.forceEnableRerolls,
  'modal displaced the Nemesis input hook')
NemesisTradeChoice(source, PresetEventArgs.NemesisBuyItemChoices, dialogue, 'sentinel', nil, 'tail', nil)
assert(tradeOpenCount == 2 and CurrentRun.NumRerolls == 4,
  'Nemesis input no longer rerolls its native trade after an observed modal')
settings.value = false
M.dispatch('set_feature', settings)
assert(HandleScreenInput == gameInput, 'modal observer kept a released Nemesis hook installed')
'''
)

cases["sell_pre_native_refusal"] = (
    BASE
    + ASYNC
    + r'''
OpenSellTraitMenu = function() error('must not enter native') end
M.dispatch('open_sell_traits', { requestId = 'pre-native' })
ScreenData.SellTraits.ComponentData.ActionBar.Children.CloseButton = nil
pending()
local observed = M.dispatch('status', { includeCatalogs = false })
assert(observed.lastAction.outcome == 'failed', 'pre-native refusal was classified unknown')
assert(not observed.runtimeOutcomeUnknown)
M.dispatch('set_rerolls', { amount = 77, requestId = 'safe' })
'''
)

for first_command, first_params in (
    ("open_sell_traits", "{}"),
    ("open_special_choice", "{ source = 'Arachne' }"),
):
    for second_command, second_params in (
        ("open_sell_traits", "{}"),
        ("open_special_choice", "{ source = 'Arachne' }"),
    ):
        cases[first_command + '_then_' + second_command] = (
            BASE
            + ASYNC
            + f'''
local queued = {{}}
thread = function(fn) queued[#queued + 1] = fn end
local nativeCalls = 0
local function nativeMenu()
  nativeCalls = nativeCalls + 1
  if nativeCalls == 1 then error('native close fault after commit') end
end
OpenSellTraitMenu = nativeMenu
OpenUpgradeChoiceMenu = nativeMenu
local first = {first_params}; first.requestId = 'first-modal'
local second = {second_params}; second.requestId = 'second-modal'
assert(M.dispatch('{first_command}', first).actionOutcome == 'accepted')
assert(M.dispatch('{second_command}', second).actionOutcome == 'accepted')
assert(#queued == 2)
queued[1]()
assert(M.dispatch('status', {{ includeCatalogs = false }}).runtimeOutcomeUnknown)
queued[2]()
local observed = M.dispatch('status', {{ includeCatalogs = false }})
assert(nativeCalls == 1, 'queued action entered native after terminal outcome unknown')
assert(observed.lastAction.requestId == 'second-modal' and observed.lastAction.outcome == 'failed',
  'queued action that never entered native was not a known refusal')
'''
            + ASSERT_UNKNOWN
        )

# The native sell screen yields, so it must open on a game thread, never inside
# the debugger dispatch, and it must leave the shared screen definition intact.
cases["sell_screen_lifecycle"] = (
    BASE
    + ASYNC
    + r'''
local original = ScreenData.SellTraits
local entered, seenScreen, closeName
OpenSellTraitMenu = function()
  entered = true
  seenScreen = ScreenData.SellTraits
  closeName = seenScreen.ComponentData.ActionBar.Children.CloseButton.Data.OnPressedFunctionName
  HandleScreenInput(registeredSellScreen())
  ActiveScreens.SellTraits = nil
end
assert(M.dispatch('open_sell_traits', { requestId = 'sell' }).actionOutcome == 'accepted')
assert(not entered, 'native sell screen opened inside the debugger dispatch')
assert(type(pending) == 'function', 'native sell screen was not deferred to a game thread')
pending()
assert(entered, 'native sell screen never opened')
assert(seenScreen ~= original, 'native sell screen used the shared screen definition')
assert(closeName == 'MacGamingTrainerCloseSellTraitScreen', 'sell screen close button not routed to the Trainer close')
assert(ScreenData.SellTraits == original, 'shared sell screen definition was not restored')
assert(original.ComponentData.ActionBar.Children.CloseButton.Data.OnPressedFunctionName == nil,
  'shared sell screen close button was rewritten')
local observed = M.dispatch('status', { includeCatalogs = false })
assert(observed.lastAction.outcome == 'opened')
assert(not observed.runtimeOutcomeUnknown)

-- Outside a store the Trainer close tears the screen down itself and never
-- fabricates Store state; inside a store it hands over to the game's close.
local calls, usedIds = {}, nil
for _, name in ipairs({ 'UseableOff', 'AltAspectRatioFramesHide', 'OnScreenCloseStarted',
  'CloseScreen', 'OnScreenCloseFinished', 'ShowCombatUI', 'SetPlayerVulnerable' }) do
  _G[name] = function(args)
    calls[#calls + 1] = name
    if name == 'UseableOff' then usedIds = args.Ids end
  end
end
CloseStoreScreen = function() error('no store is open') end
CurrentRun.CurrentRoom.Store = nil
local screen = { Name = 'SellTraitScreen',
  Components = { PurchaseButton1 = { Id = 11 }, PurchaseButton2 = { Id = 12 }, CloseButton = { Id = 13 } } }
MacGamingTrainerCloseSellTraitScreen(screen, {})
assert(table.concat(calls, ',') == 'UseableOff,AltAspectRatioFramesHide,OnScreenCloseStarted,'
  .. 'CloseScreen,OnScreenCloseFinished,ShowCombatUI,SetPlayerVulnerable', table.concat(calls, ','))
assert(#usedIds == 2, 'sell screen purchase buttons stayed usable')
assert(CurrentRun.CurrentRoom.Store == nil, 'Trainer close fabricated Store state')
local storeClosed
CurrentRun.CurrentRoom.Store = { StoreOptions = {} }
CloseStoreScreen = function(closing) storeClosed = closing end
MacGamingTrainerCloseSellTraitScreen(screen, {})
assert(storeClosed == screen, 'sell screen inside a store did not use the native store close')
'''
)

# Echo's choice reads the run's last reward. The Trainer lends a synthetic one
# only while the native menu runs and never overwrites a real one.
cases["echo_last_reward"] = (
    BASE
    + ASYNC
    + r'''
local seen
OpenUpgradeChoiceMenu = function() seen = CurrentRun.LastReward end
CurrentRun.LastReward = nil
assert(M.dispatch('open_special_choice', { source = 'Echo', requestId = 'echo-empty' }).actionOutcome == 'accepted')
pending()
assert(seen and seen.Name == 'MaxHealthDrop', 'Echo choice opened without a last reward')
assert(CurrentRun.LastReward == nil, 'Echo choice leaked its synthetic last reward')

local real = { Type = 'Boon', Name = 'RealReward' }
CurrentRun.LastReward = real
assert(M.dispatch('open_special_choice', { source = 'Echo', requestId = 'echo-real' }).actionOutcome == 'accepted')
pending()
assert(seen == real and CurrentRun.LastReward == real, 'Echo choice replaced the run last reward')

CurrentRun.LastReward = nil
OpenUpgradeChoiceMenu = function() seen = CurrentRun.LastReward; error('native fault') end
M.dispatch('open_special_choice', { source = 'Echo', requestId = 'echo-fault' })
pending()
assert(seen and seen.Name == 'MaxHealthDrop')
assert(CurrentRun.LastReward == nil, 'Echo choice kept its synthetic last reward after a native fault')
'''
)

# A special-blessing choice leaves no trace of the Trainer's synthetic loot in
# the run: its history entries and loot pickup are rolled back.
cases["special_choice_history"] = (
    BASE
    + ASYNC
    + r'''
OpenUpgradeChoiceMenu = function(source)
  CurrentRun.LootChoiceHistory = CurrentRun.LootChoiceHistory or {}
  table.insert(CurrentRun.LootChoiceHistory, { Name = source.Name })
  GameState.LootPickups[source.Name] = 1
end
CurrentRun.LootChoiceHistory = nil
M.dispatch('open_special_choice', { source = 'Arachne', requestId = 'history-absent' })
pending()
assert(CurrentRun.LootChoiceHistory == nil, 'special choice left a synthetic run history')
local history = { { Name = 'RealChoice' } }
CurrentRun.LootChoiceHistory = history
M.dispatch('open_special_choice', { source = 'Arachne', requestId = 'history-present' })
pending()
assert(CurrentRun.LootChoiceHistory == history and #history == 1 and history[1].Name == 'RealChoice',
  'special choice changed the run history')
assert(GameState.LootPickups.MacGamingTrainerSpecial_Arachne == nil, 'special choice left a synthetic loot pickup')
'''
)

for empty_mode in ("empty", "ineligible"):
    empty_pool = (
        "PresetEventArgs.ArachneCostumeChoices.UpgradeOptions = {}"
        if empty_mode == "empty"
        else "for _, option in ipairs(basePool) do CurrentRun.PickedTraits[option.ItemName] = true end"
    )
    cases["arachne_" + empty_mode + "_preparation"] = (
        BASE
        + ASYNC
        + r'''
local menus, rewards, costumes, draws = 0, 0, 0, 0
local seeds = {}
local nativeRemoveRandom = RemoveRandomValue
RandomSynchronize = function(seed) seeds[#seeds + 1] = seed end
RemoveRandomValue = function(pool)
  assert(#seeds == 1 and seeds[1] == 13, 'choice draw lost native synchronization order')
  draws = draws + 1
  return nativeRemoveRandom(pool)
end
OpenUpgradeChoiceMenu = function(source)
  menus = menus + 1
  assert(#source.UpgradeOptions == 3)
  rewards = rewards + 1
  HandleScreenInput(registeredChoiceScreen(source))
  ScreenAnchors.ChoiceScreen, ActiveScreens.UpgradeChoice = nil, nil
end
SetupCostume = function() costumes = costumes + 1 end
M.specialChoiceRun = CurrentRun
M.specialChoiceOpens = { Arachne = 4 }
local choices = PresetEventArgs.ArachneCostumeChoices.UpgradeOptions
'''
        + empty_pool
        + r'''
local ok, message = pcall(M.dispatch, 'open_special_choice', {
  source = 'Arachne', requestId = 'no-candidates', includeCatalogs = false,
})
assert(not ok and tostring(message):find('No eligible special blessings are available', 1, true)
  and not tostring(message):find('MGT_OUTCOME_UNKNOWN', 1, true),
  'empty Arachne choice crossed action acceptance and tainted mutation trust')
assert(pending == nil and menus == 0 and rewards == 0 and costumes == 0,
  'empty Arachne choice queued a native menu or reward')
assert(M.specialChoiceOpens.Arachne == 4 and #seeds == 0 and draws == 0,
  'empty Arachne choice changed its open count or native RNG state')
assert(not M.dispatch('status', { includeCatalogs = false }).runtimeOutcomeUnknown,
  'empty Arachne choice closed unrelated mutations')
M.dispatch('set_rerolls', { amount = 77, requestId = 'after-empty-counter', includeCatalogs = false })
assert(CurrentRun.NumRerolls == 77, 'known empty choice prevented a later counter action')

PresetEventArgs.ArachneCostumeChoices.UpgradeOptions = choices
CurrentRun.PickedTraits = {}
local accepted = M.dispatch('open_special_choice', {
  source = 'Arachne', requestId = 'present-candidates', includeCatalogs = false,
})
assert(accepted.actionOutcome == 'accepted' and M.specialChoiceOpens.Arachne == 5
  and #seeds == 1 and seeds[1] == 13 and draws == 3,
  'present Arachne choice lost ordinary count/RNG preparation')
pending()
assert(menus == 1 and rewards == 1 and costumes == 1,
  'present Arachne choice did not finish the native menu/reward/costume flow once')
assert(M.dispatch('status', { includeCatalogs = false }).lastAction.outcome == 'opened')
'''
    )

for stage in ("synchronize", "draw"):
    fault = (
        "RandomSynchronize = function() changed = changed + 1; error('RNG synchronization fault') end"
        if stage == "synchronize"
        else "RemoveRandomValue = function() changed = changed + 1; error('candidate draw fault') end"
    )
    cases["arachne_preparation_" + stage + "_fault"] = (
        BASE
        + ASYNC
        + r'''
local changed = 0
'''
        + fault
        + r'''
local ok, message = pcall(M.dispatch, 'open_special_choice', {
  source = 'Arachne', requestId = 'changed-planning-state', includeCatalogs = false,
})
assert(not ok and tostring(message):find('MGT_OUTCOME_UNKNOWN', 1, true),
  'failure after native planning mutation became a retryable empty choice')
assert(changed == 1 and M.specialChoiceOpens.Arachne == 1 and pending == nil,
  'planning-fault fixture did not preserve its real mutation evidence')
'''
        + ASSERT_UNKNOWN
    )

with tempfile.TemporaryDirectory(prefix="mgt-native-outcomes-") as temporary:
    for name, source in cases.items():
        harness = Path(temporary) / (name + ".lua")
        harness.write_text(source)
        result = subprocess.run(
            [LUA, str(harness), str(ROOT / "Modules/hades2/runtime/hades.lua"), str(RESIDENT_DISPATCH_CONTRACT)],
            capture_output=True,
            text=True,
            timeout=30,
        )
        assert result.returncode == 0, name + "\n" + result.stdout + result.stderr

print("hades2_native_operation_outcomes_ok")
