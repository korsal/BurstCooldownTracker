# BurstCooldownTracker — Technical Overview

## Purpose

BurstCooldownTracker shows a compact **icon bar** of your **burst (major
offensive) cooldowns** and tells you, at a glance, which are **ready**, which
are **firing right now** (buff up), and which are **on cooldown** — so you can
line them up for a burst window.

It focuses on the burst sources that are otherwise awkward to watch:

- **PvP trinkets** (on-use *Badge of \<type\>*, proc *Insignia of \<type\>*),
- **profession procs** — tailoring cloak **embroideries** (Swordguard/Darkglow/
  Lightweave) and engineering glove **tinkers** (Synapse Springs / Phase
  Fingers),
- any **custom spell** the player adds by ID.

Non-burst PvP trinkets (CC-break *Medallion* / defensive *Emblem*) are
explicitly excluded.

Files:

```
BurstCooldownTracker/
├── BurstCooldownTracker.toc   # Interface 50504, SavedVariables: BurstCooldownTrackerDB
├── BurstCooldownTracker.lua   # entire addon (single file)
└── docs/project-overview.md   # this document
```

Version: **1.2.1**. Target client: **MoP Classic 5.5.4** (interface `50504`),
modern engine. SavedVariables: `BurstCooldownTrackerDB`. Slash: `/bct` (+ `config`,
`size`, `lock`/`unlock`, `reset`, `scan`).

---

## End-user behavior

A movable bar of icons, one per tracked source. Each icon has three states:

| State | Look | Meaning |
|---|---|---|
| **ready** | bright icon | usable now |
| **active** | bright icon + pulsing gold glow + green timer | its buff is up (buff time remaining) |
| **cooldown** | desaturated icon + cooldown swipe + amber timer | on cooldown (time remaining) |

Extras drawn on the icon:

- A small **white stack counter** in the bottom-right corner (e.g. Tigereye Brew
  charges while idle) — driven by an optional secondary "stack" aura.
- The timer text sits on an **overlay frame above the cooldown swipe**, so it is
  never dimmed by the darkening sweep.

Configuration lives in a **Settings-canvas panel** (`/bct config`): bar icon
size, bar anchor/grow direction, an **Add spell** row, and one **card per tracked
source** with a *Track* toggle, editable *Buff Spell ID*, *Hidden CD* (procs
only), a live *buff icon*, a *Show buff icon on bar* toggle, and — where relevant
— a *Group with Badge* toggle or a compact *Del* button. Menu icons carry a thin
gray border.

---

## Architecture

One file, top-to-bottom: known-items database → SavedVariables/init → **visual
layer** (anchor, icon pool, state machine, layout/render) → detection & settings
model → settings panel → **tracking driver** → slash command → bootstrap.

The design deliberately separates a reusable **visual layer** from the
**domain logic** that drives it. The visual layer knows nothing about trinkets
or buffs; it just renders a list of entries.

### Public object (`BCT`, global `BurstCooldownTracker`)

- `BCT.data` — the array currently displayed by the bar (one entry per icon).
- `BCT.db` — the **per-character** settings table (see SavedVariables).
- `BCT.pos` — alias of `BCT.db`; bar position fields (`anchor/x/y`) live here.

### Visual layer (the reusable widget)

The bar is an **anchor frame** plus a lazily-grown **pool of icon buttons**
(`icons[]`). It is driven entirely through two methods:

```lua
BCT:SetData({                    -- replace the whole displayed set (relayout)
    { texture=<fileID>, state="ready"|"active"|"cooldown",
      remaining=<sec>, cdStart=<GetTime>, cdDuration=<sec>, stacks=<n> },
    ...
})
BCT:Render()                     -- cheap re-apply of BCT.data onto the icons
```

- **`CreateIcon`** builds one button: icon texture, a `Cooldown`
  (`CooldownFrameTemplate`, native numbers hidden + `noCooldownCount=true` to opt
  out of OmniCC), an **overlay frame** (frame level = cooldown +5) holding the
  center timer + corner stack text, a thin black border, and the animated glow.
- **`SetState`** transitions a button between the three states, and only on
  change (glow Play/Stop, desaturation, timer color).
- **`ApplyIconState`** applies one `BCT.data` entry to a button: swaps the
  texture if it changed (merged slots switch icons), sets state, writes the
  center timer (`remaining`) or clears it, writes the corner stack count, and
  drives the cooldown swipe (`SetCooldown`/`Clear`, guarded by `btn.cdStart`).
- **`LayoutIcons`** sizes/positions the row, scales the glow overhang and the two
  fonts to the icon size, and hides pool leftovers.

The animated glow is `Interface\SpellActivationOverlay\IconAlert` (a sub-rect),
`ADD` blend, tinted gold, pulsed by a looping alpha `AnimationGroup`.

### Bar placement (`ApplyPosition`, drag handlers)

The bar grows away from its anchored edge: **LEFT → right**, **RIGHT → left**,
**CENTER → both**. `ApplyPosition` pins `db.anchor` (LEFT/CENTER/RIGHT) to
`UIParent` **CENTER** + offset; because the anchored edge is fixed, `SetSize`
during layout extends the row in the chosen direction. Dragging stores the
anchored edge's position **relative to screen center** and re-anchors, so the
grow direction survives a move.

### Detection model (`DetectItems`)

Returns a fresh descriptor list each call (equipment can change). Sources:

- **Trinkets** (slots 13/14): `GetInventoryItemID` → `GetItemInfo`. Skipped if
  the name matches `IGNORED_ITEMS`. Matched against `KNOWN_ITEMS` by **name
  substring** for `buff`/`group`/`prio`/`apiCd`/`cooldown`; `apiCdSlot` is set
  when the item is on-use (`GetItemSpell` returns a use effect, **or** the known
  entry has `apiCd`).
- **Cloak embroidery** (slot 15) / **glove tinker** (slot 10): only if the player
  has the matching **profession** (by `skillLine` ID — language-independent) and
  the slot is enchanted (`GetSlotEnchantID`, parsed from the item link). The
  glove entry additionally **requires an on-use effect** (a plain enchant / no
  tinker is skipped) — detected via `GetItemSpell`, a known tinker name, **or the
  localized "Use:" tooltip line** (`SlotHasUseEffect`, language-independent, so a
  tinker-only glove is still found on any client). Name & buff resolved via
  `MatchKnownEnchant` (tooltip scan), else a default buff, else the buff's own
  spell name at display time.
- **Custom spells**: everything in `db.spells`, with `spellCd = spellID` so the
  cooldown reads from `GetSpellCooldown`.

Each detected entry carries a stable **key** (`item:<id>` / `ench:<enchantID>` /
`spell:<id>`); saved settings hang off that key via `GetItemSettings`, which
lazily creates them and **backfills** newly-known defaults (buff, hidden CD)
without clobbering user edits.

### Tracking driver (`RebuildTracking` + `TrackingUpdate`)

`tracked` is a list of **slots**; each slot has one or more **members**. Members
that share a `group` (e.g. on-use Badge + Synapse Springs, which can't be used
together) live on **one bar slot** and are shown one at a time.

- **`RebuildTracking`** walks `DetectItems`, keeps enabled sources that are
  trackable, groups members (a secondary member opts out via its `grouped`
  flag), sorts members within a slot by `prio`, then orders slots **proc-first,
  then API-cooldown**, and hands `SetData` one icon per slot.
- **`TrackingUpdate`** (throttled ~0.1 s `OnUpdate`) re-scans the player's buffs
  **only when an aura changed** (`ScanTrackedBuffs`, gated by a `buffsDirty` flag
  raised by a unit-filtered `UNIT_AURA`), recomputes each member's live state from
  the cached expirations, picks which member the slot shows, copies its
  state/timer/texture/stacks into `BCT.data`, and calls `Render`. Timer strings
  are rebuilt only when the displayed value changes, to avoid per-tick garbage.
- **Multi-ID matching:** a member's `buffSpellID` / `stackBuffID` are **lists**;
  `UpdateMember` matches the first id present, so a source that changes spell ID
  by context (e.g. an arena/PvP variant) is still tracked.

**Slot display rule** (matches how a burst rotation reads):
show the highest-priority member that **isn't on cooldown**; if all are on
cooldown, show the one that **comes off soonest**. So the primary (e.g. Badge) is
shown when ready/active, the secondary (Synapse) takes over while the primary is
on cooldown, and whichever recovers first is shown when both are down.

**Cooldown source per member** (`TrackedCooldown`): on-use item →
`GetInventoryItemCooldown(slot)`; spell → `GetSpellCooldown(spellID)`; proc →
a **manual hidden ICD** counted from the buff's rising edge (`cdEnd = now + icd`).
The `> 1.5` guard ignores the GCD-length blip.

---

## Key functions

| Function | Role |
|---|---|
| `CreateIcon` / `LayoutIcons` | build one icon button / size & place the row |
| `SetState` / `ApplyIconState` | three-state visuals / apply one data entry |
| `BCT:SetData` / `BCT:Render` | replace displayed set / cheap re-render |
| `BCT:SetIconSize` / `BCT:ApplyPosition` / `BCT:ApplyVisibility` | live size / anchor+grow / show-hide |
| `DetectItems` | descriptor list of equipped burst items + custom spells |
| `KnownItem` / `MatchKnownEnchant` / `IsIgnoredItem` | database lookups (name / tooltip / blocklist) |
| `HasSkillLine` | profession check by skillLine ID (locale-independent) |
| `GetSlotEnchantID` / `GetSlotEnchantText` | enchant id (from link) / green tooltip line |
| `GetItemSettings` | per-key saved settings, lazily created + default backfill |
| `BCT:RebuildTracking` | build slots/members from detection + settings |
| `ScanTrackedBuffs` / `UpdateMember` / `TrackedCooldown` | per-tick buff scan / member state / cooldown source |
| `TrackingUpdate` | the throttled driver that feeds `BCT.data` |
| `BuildConfigPanel` / `BCT:RefreshConfig` / `CreateCard` | settings panel / repopulate / one card |
| `GetPlayerSpells` | spellbook abilities with a cooldown, for the Pick-a-spell list |
| `BCT:OpenConfig` / `BCT:ReportEquipment` | open panel / `/bct scan` chat dump (equipment + current buffs) |

---

## Events

Single event frame, `PLAYER_LOGIN`-driven:

- **`PLAYER_LOGIN`** — `InitDB`, create the anchor, apply position/visibility,
  `pcall(BuildConfigPanel)`, `RebuildTracking`, install the `OnUpdate` driver,
  register `PLAYER_EQUIPMENT_CHANGED`, and schedule a **delayed rebuild**
  (`C_Timer.After(2, …)`) because equipped-item info (`GetItemInfo`/`GetItemSpell`
  /tooltips) may not be cached at login.
- **`PLAYER_EQUIPMENT_CHANGED`** → `RebuildTracking` (trinket/enchant swaps).
- **`UNIT_AURA`** (unit-filtered to the player) → raises `buffsDirty` so the next
  tick re-scans buffs; between aura changes no scan runs.
- The config panel's **`OnHide`** also calls `RebuildTracking`, so edits made in
  the panel apply to the bar when it closes; **`OnShow`** repopulates it.

Panel setup is wrapped in `pcall` so a template mismatch can't break addon load.

---

## Configuration

### SavedVariables (`BurstCooldownTrackerDB`)

**Everything is per character** — a different toon can have different trinkets,
a different Synapse Springs stat variant, and its own bar size/position.

```lua
BurstCooldownTrackerDB = {
  chars = {
    ["Name-Realm"] = {
      -- bar / layout
      iconSize = 40, spacing = 4, locked = false, shown = true,
      anchor = "LEFT",            -- LEFT=grow right, CENTER=both, RIGHT=left
      x = 0, y = 150,             -- anchor-point offset from screen center

      schema = 2,                 -- settings-layout version (drives migration)

      -- per-item settings, keyed by DetectItems key
      -- buffSpellID / stackBuffID are LISTS of spellIDs (match any present)
      items = {
        ["item:91099"]  = { enabled=true, buffSpellID={126690}, stackBuffID={}, cooldown=0 },   -- Badge
        ["ench:125489"] = { enabled=true, buffSpellID={125489}, stackBuffID={}, cooldown=55 },  -- Swordguard
        ["ench:..."]    = { enabled=true, buffSpellID={96228},  stackBuffID={}, grouped=true }, -- Synapse
      },

      -- custom user-added spells
      spells = {
        -- Tigereye Brew: world + arena stack-aura ids, buff icon shown on the bar
        [116740] = { enabled=true, buffSpellID={116740}, stackBuffID={1247279, 125195}, useBuffIcon=true },
      },
    },
  },
}
```

`InitDB` selects `chars["Name-Realm"]` (creating it), copies `DEFAULTS` for
missing keys, **migrates** older single-ID buff/stack fields to lists
(`schema < 2`, idempotent), and points both `BCT.db` and `BCT.pos` at it.
Per-source settings are created lazily by `GetItemSettings`.

Per-source fields: `enabled` (Track), `buffSpellID` (**list** of auras shown
while active — first present matches), `cooldown` (proc hidden ICD; ignored for
API-cooldown sources), `grouped` (secondary group member opt-in), `stackBuffID`
(**list**; spells: aura whose stack count to show while idle), `useBuffIcon`
(draw the buff's icon on the bar instead of the item/gear icon).

### Known-items database (top of file)

Editable tables — one line adds a source:

- **`KNOWN_ITEMS`** — trinkets matched by **name substring** (season prefix
  ignored; the buff id is constant per type across seasons). Fields
  `pat, buff, apiCd, cooldown, group, prio`. All six PvP types are filled
  (Badge on-use / Insignia proc × Conquest/Dominance/Victory).
- **`KNOWN_ENCHANTS`** — embroideries/tinkers matched by a **tooltip-line
  substring**. Fields `pat, name, buff, cooldown`.
- **`IGNORED_ITEMS`** — name substrings never tracked (Medallion / Emblem).

### Settings panel (ESC → Options → AddOns, or `/bct config`)

Built once under `pcall`, registered via `Settings.RegisterCanvasLayoutCategory`
(legacy `InterfaceOptions_AddCategory` fallback). Fixed header — **Bar icon
size** slider (`OptionsSliderTemplate`, applies live), **Bar anchor** radio group
(`UIRadioButtonTemplate`), and an **Add spell** row — above a **scrollable card
list** (`UIPanelScrollFrameTemplate` + content frame, mouse wheel + scrollbar).

**Add spell** row: a *Spell ID* box + *Add*, or a **Pick a spell…** button that
opens a custom **scrollable popup** of the character's spellbook abilities that
have a real cooldown (`GetPlayerSpells` — active, non-passive, `GetSpellBaseCooldown
> 1.5s`, sorted by name; icon + name rows). Selecting a row adds it immediately.
An added spell's buff defaults to the ability itself (`buffSpellID = spellID`),
so no buff id is typed.

Each **card** (`RefreshConfig` shows/hides parts by source type): item icon +
name (both menu icons carry a thin gray border), *Track* checkbox, and a field
row. *Buff Spell ID* and *Stacks Buff ID* accept **comma-separated ID lists**
(`ParseIDList` / `FormatIDList`). *Buff Spell ID* is hidden only when it is the
single id equal to the ability itself (spells whose buff is themselves); it
reappears once alternate ids are added. Then either *Hidden CD* (procs) or nothing
(API-cooldown), sharing its slot with *Stacks Buff ID* (custom spells only). A
large centered *buff icon* (live-updates from the first buff id), a right-aligned
**Track / Show buff icon on bar / Group with Badge** toggle column, and — for
custom spells — a compact **Del** button under the icon.

---

## Slash commands

- **`/bct`** (or `toggle`) — show/hide the bar.
- **`/bct config`** (or `options`) — open the settings panel.
- **`/bct size <n>`** — set bar icon size (16–128), applies live.
- **`/bct lock`** / **`/bct unlock`** — freeze / allow dragging the bar.
- **`/bct reset`** — wipe **this character's** settings and reload (`chars[key] = nil`).
- **`/bct scan`** — chat dump of equipped trinkets + cloak/glove enchant ids
  **and the player's current buffs** (id / name) — used to find a proc's buff id.

---

## Compatibility / porting notes

Relies on MoP-Classic (modern-engine) APIs, using the **global multi-return**
forms confirmed on 5.5.4:

- `UnitBuff` (no-rank signature; `count` @3, `expirationTime` @6, `spellID` @10),
  `GetSpellCooldown`, `GetSpellInfo`/`GetSpellTexture`.
- `GetInventoryItemID/Link/Texture/Cooldown`, `GetItemInfo`, `GetItemSpell`.
- `GetProfessions` / `GetProfessionInfo` (`skillLine` @7; **holes** in
  `GetProfessions` results — slots are read individually, never `ipairs`-scanned).
- `Cooldown`/`CooldownFrameTemplate`, `BackdropTemplate` + `SetBackdrop`,
  `Settings.*` canvas API, `OptionsSliderTemplate`, `UIRadioButtonTemplate`,
  `UIPanelScrollFrameTemplate`, `InputBoxTemplate`, `SpellActivationOverlay`
  textures.

When porting to another branch, re-verify: the `.toc` interface number; the
`UnitBuff` field order; that `GetItemSpell` reflects an enchant's on-use effect
(the glove-tinker detection depends on it); and the profession `skillLine` IDs
(Engineering 202 / Tailoring 197). See the repo-wide
`MoP-Classic-AddOn-Porting-Notes.md` for general gotchas.

---

## Known issues / follow-ups

- **Name matching for trinkets is locale-sensitive.** `KNOWN_ITEMS` matches the
  English name substring ("Badge of Conquest"). On a localized client these
  suffixes differ, so auto-fill wouldn't fire (the user can still enter the buff
  id manually). Enchant matching (`MatchKnownEnchant`) shares this caveat; both
  fall back cleanly. A per-locale pattern set would fix it.
- **Glove-tinker buff variant.** Synapse Springs has three stat variants
  (Agi/Str/Int); the default guess is the Agility id `96228`. `GetItemSpell` on
  the enchanted glove link *may* return the correct variant (used if present),
  otherwise the user corrects it in the panel.
- **Only self-buffs / self-cooldowns.** By design the addon tracks the player's
  own sources only (no inspect / combat-log detection of others).
- **Weapon RPPM enchants (not added).** MoP weapon enchants (Dancing Steel,
  Windsong, Jade Spirit, …) proc on **RPPM**, not a fixed ICD — so there is no
  meaningful "hidden CD" to count down; they'd track buff-only (`cooldown = 0`).
  Not wired up yet.
- **Unknown proc trinkets need manual ICD.** No API exposes a proc's internal
  cooldown, so proc sources rely on the `cooldown` value (from the database or
  the *Hidden CD* field), timed from the buff's rising edge — an estimate, not a
  synced timer.
- **Lightweave Embroidery buff unconfirmed.** The other embroideries are filled
  (Swordguard 125489, Darkglow 125488); Lightweave is likely 125487 by the
  sequential pattern but is left out until verified in-game (`/bct scan`).
