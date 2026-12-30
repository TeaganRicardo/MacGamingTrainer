# Unity time scale (0.2.75 / Steam 26865333)

Installed arm64 GameAssembly UUID C76358F1-2D73-3D47-B37A-3599E8933062, UnityPlayer UUID 311D89B8-9D0D-362E-A8DD-E5A04FE8C188. Static evidence only; real-game effect testing for this change is pending owner availability.

The game has its own speed settings. `MaJiang.PlayMaJiang.TimeScaleButton` type 1364 has BeforeHuOptions, AfterHuOptions, AutoJiFenOptions, _curTimeScale, _preDisableScale, _inDisableScale and _autoJiFenOn. Saver has three distinct _playTimeScale* fields; the UI uses the engine's clock plus temporarily saved values. Replacing its configured scale or the raw Unity scale would overwrite or compound the game's auto-play, menu, tutorial and suspension behavior.

The installed UnityEngine.CoreModule.dll metadata has `UnityEngine.Time.get_timeScale() -> System.Single` (58341, token 0x060027ab) and `set_timeScale(System.Single) -> Void` (58342, token 0x060027ac). The exact CodeGenModule at arm64 RVA 0x64bafb0 points to the method table at 0x68c1940. Token indexes resolve to arm64 RVA:

| Managed wrapper | RVA | Writable cached internal-call slot |
| --- | --- | --- |
| get_timeScale | 0x5021e1c | 0x693f6f0 |
| set_timeScale | 0x5021e5c | 0x693f6f8 |

Their machine instructions load/tail-call the cached pointer. On null, the wrapper resolves the exact string `UnityEngine.Time::get_timeScale()` or `UnityEngine.Time::set_timeScale(System.Single)` and stores the pointer in that slot. `il2cpp_resolve_icall` is exported at 0x6ba25c. Both cache slots are in the non-executable __DATA,__bss section (0x6922c78 + 0x24650 bytes). Binding requires the exact installed GameAssembly identity and wrapper fingerprint, verified writable non-executable pages, and both resolved pointers inside the exact UnityPlayer image.

Scanning the actual arm64 `il2cpp` code section found 33 direct getter calls and 15 setter calls. The setter callsites include:

- MenuButtonEscClicker.OnClick / OnMenuClosed / OnDestroy (0x3854230 / 0x3854314 / 0x385433c).
- TimeScaleButton.Start / DisableScale / RestoreScale / OnClick / OnDestroy / OnTing / OnAutoJiFenSetValue / OnMaJiangRoundEnd (0x385f7a0 / 0x385f970 / 0x385f980 / 0x385fb14 / 0x385ff6c / 0x38600d0 / 0x3860344 / 0x3860494).
- GuildHint.Show / UpdateData (0x3948a3c / 0x3948f54), GameMapMgr.EnterFight (0x3d40680), GameManager.ResumeAudio (0x3dc9510). GameManager.SuspendAudio reads the getter (0x3dc93b4).

The exact stock pathways already converge on these two slots. The trainer composes the requested factor with the game's stock setter and returns the stock scale to managed readers, avoiding compounding restoration and auto-play values. The original engine getter independently confirms the real effective value. Stock pause remains zero; non-neutral speed is not claimed until effective scale is measurable. An unrelated engine write invalidates readback and is not overwritten by a stale release. Both wrappers are neutral until the first explicit speed change and after release; only one data-hook installation, no instruction patch, no periodic sampling. The authenticated lease lifecycle releases only the exact owned scale. The portable fixture proves stock transitions, pause/resume, external overwrite, ignored/clamped setters, neutralization, bounds and exact readbacks; it does not replace macOS real-game acceptance.

## Force Pause disposition

Stock MenuButtonEscClicker.OnClick (method 8481, 0x38541c4) passes its enabled/click guard, disables its own control at 0x38541f0, activates its real menu object at 0x3854210, reads and saves stock Time.timeScale at 0x3854218–0x385421c, then uses the exact native setter with floating zero at 0x3854220–0x3854230. OnMenuClosed (8482) restores control and previous clamped scale at 0x38542ac, 0x3854308–0x3854314. OnDestroy restores 1 at 0x3854334–0x385433c. This is the real built-in pause/resume action and already accessible with Esc. The current trainer speed hook preserves that stock pause and native menu behavior.

Raw Time.timeScale zero on its own is not a global suspension contract: the exact installed UnityEngine.Time.get_unscaledDeltaTime (0x5021ba0) has direct MaJiang callers LimitExceededHintPanel.Update (0x3853a2c) and LongPressUI.Update (0x38969bc), whose latter body accumulates elapsed unscaled time then invokes the ordinary UI event at 0x38969e8. GuildHint also reads realtimeSinceStartup independently. Therefore a bare zero coefficient while gameplay control remains active would not be equivalent to the built-in pause and might still accept native input events. No superior additional player outcome is proved. Drop the external Force Pause candidate rather than offer a duplicate Esc action or a misleading zero-speed control.

Final ownership regression: a failed neutralization keeps the last exact engine readback and suppresses a new non-neutral operation while that owned value persists. If the stock game or another independent engine write later supersedes that exact readback, release succeeds without restoring stale stock over the newer engine value; the pending reset must not remain latched forever. The portable SpeedState repeats this exact ignored-release → foreign-write → neutral-readback path.
