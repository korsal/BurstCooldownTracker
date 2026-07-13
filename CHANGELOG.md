# Changelog

## [1.2.1] - 2026-07-13

### Fixed
- Gloves with **only an engineering tinker** (no other enchant) were not shown in
  the list. On-use enchants are now detected by the tooltip's "Use:" line, which
  also works on localized clients.

## [1.2.0] - 2026-07-12

### Added
- **Buff Spell ID** and **Stacks Buff ID** now accept **several IDs separated by
  commas**, so a source that changes spell ID by context is still matched — e.g.
  Tigereye Brew stacks are `1247279` in the world but `125195` on arena; enter
  both (`1247279, 125195`).
- Per-source **Show buff icon on bar** toggle — draw the buff's icon on the bar
  instead of the item / gear icon.

### Changed
- Config panel tidy-up: right-aligned **Track / Show buff icon / Group with
  Badge** column, a compact **Del** button under the icon for custom spells, and
  gray borders around the menu icons.
- Existing settings migrate automatically (single IDs become lists) — profiles
  are preserved.

### Fixed
- Steadily rising memory use while the bar was running (per-tick timer string
  churn).
- Lower CPU: player buffs are re-scanned on aura changes instead of on every
  frame tick.

## [1.1.0] - 2026-07-06

### Added
- **Add spell** can now **pick an ability from a scrollable list** of your
  cooldown abilities — no need to look up spell IDs.
- Full PvP trinket database — all six types (on-use *Badge* and proc *Insignia*
  × Conquest / Dominance / Victory) recognised across seasons.

### Changed
- Adding a spell only needs a Spell ID (its buff is the ability itself); the
  Buff Spell ID field is hidden when the buff equals the ability.
- `/bct reset` now wipes **the current character's** settings (reloads UI).
- `/bct scan` also lists your current buffs, to help find a proc's buff id.

## [1.0.0] - 2026-07-04

Initial release.

### Added
- Movable icon bar with ready / buff-active / cooldown states, a per-icon timer,
  an animated glow while a buff is up, and a small corner stack counter (e.g.
  Tigereye Brew charges).
- Automatic detection of equipped burst sources — PvP trinkets, tailoring cloak
  embroideries, and engineering glove tinkers — with buff IDs and cooldowns from
  a built-in database. Non-burst trinkets (*Medallion* / *Emblem*) are excluded.
- Custom spell tracking — add / remove by spell ID.
- Settings panel: per-source Track toggle, editable Buff Spell ID / Hidden CD,
  live buff icon, slot grouping (e.g. on-use trinket + Synapse Springs), bar icon
  size, and bar anchor / grow direction. Scrollable card list.
- Per-character settings.
- Slash commands: `/bct`, `config`, `size`, `lock` / `unlock`, `reset`, `scan`.
