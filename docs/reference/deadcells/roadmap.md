# Dead Cells development roadmap

The immediate scope is consistent presentation and staged live feature work. The installed supported build remains the authority for runtime compatibility. Test with disposable data; keep real profiles and Steam Cloud out of automated tests.

## 1. Workbench and tool consistency

See issue #1025 and the module UX acceptance guide. Keep the existing Dead Cells gameplay, Save, and Workshop contracts. Deliver stable stopped/menu/active layouts using shared controls, accurate connection affordances, search/row availability, unobtrusive observation, and a Save Stage dialog that owns its input until acceptance. Only then expand the real-time controls.

Use the same interaction vocabulary as Hades where the behavior matches: **Game Speed** is an observed multiplier, **Freeze Run Timer** is a switch separate from the read-only timer, and **Generate Equipment** creates a pickup rather than equipping it. **Keep Health Full** is automatic healing, not immunity. **Take Selected Exit** acts on an explicitly chosen exit in this area and never carries a selection across runs. Empty rosters explain what is missing, with no pretend removal buttons. A confirmed result belongs to the run or area that produced it, not to the next action.

## 2. First real-time features

| Feature | Expected behavior | Acceptance |
| --- | --- | --- |
| Skill cooldown | An explicit live toggle keeps eligible equipped skills ready after normal use; it does not synthesize procs. | Test both slots, equipment replacement, off, Disable All, and a new run. |
| Ammo and charges | Preserve normal shots and effects while preventing ordinary consumption for eligible equipment. Unsupported items have a reason. | Cover bows and observed limited charges separately; off restores the normal consumption rule with no grant. |
| Ordinary-hit immunity | Prevent ordinary incoming loss of health. Separate from auto-heal. Curse, scripted death and transitions keep their normal semantics unless separately designed. | Compare the same normal hit with off/on/off. Verify other death paths still behave and disabling restores the ordinary rule. |
| Damage multiplier | Bounded live outgoing damage scale, default 1×, initially validated on regular enemies. Preserve invulnerable and scripted phases. | Compare the same eligible hit at 1× and one alternative, restore 1×, and check that phase and one-hit behavior are not bundled. |

Use the common workbench, focus and pending/observed state. Expose only confirmed capabilities. Game readback, stale-lifetime protection, an off switch and Disable All are acceptance checks; do not replay a timed-out one-shot action. Previewed settings are not active until reported by the game.

## 3. After first feature acceptance

Consider spend protection (not the same as editing gold/cells or multiplying rewards), editable maximum health, flask retention, extra jumps, and hit-streak protection. Keep one-hit behavior, global force-pause or unrestricted transitions separate. Workshop modifiers and vanilla Assist/Training Room are alternatives, not equivalent to live control.
