# Changelog

## [1.0.0] - 2026-07-05

Initial public release.

### Added
- Movable icon bar with ready / buff-active / cooldown states, a per-icon timer,
  animated glow while a buff is up, and a corner stack counter.
- Automatic detection of equipped PvP trinkets (on-use *Badge*, proc *Insignia*),
  tailoring cloak embroideries, and engineering glove tinkers, with buff IDs and
  cooldowns from a built-in database; non-burst trinkets (*Medallion* / *Emblem*)
  are excluded.
- Custom spell tracking — add/remove by spell ID; cooldown read from the game.
- Settings panel: per-source track toggle, editable Buff Spell ID / Hidden CD,
  live buff icon, slot grouping (e.g. on-use trinket + Synapse Springs), bar icon
  size and anchor/grow direction.
- Per-character settings; scrollable options list.
- Slash commands: `/bct`, `config`, `size`, `lock`/`unlock`, `reset`, `scan`.
