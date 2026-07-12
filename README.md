# Burst Cooldown Tracker

A compact, movable **icon bar** that shows your **burst (major offensive) cooldowns** at a glance — so you can line them up for a burst window.

Built for **World of Warcraft: Mists of Pandaria Classic (5.5.4)**.

## What it tracks

*   **PvP trinkets** — on-use _Badge of <type>_ and proc _Insignia of <type>_ (recognised across all seasons). Non-burst trinkets (_Medallion_, _Emblem_) are ignored.
*   **Profession procs** — tailoring cloak **embroideries** (Swordguard / Darkglow / Lightweave) and engineering glove **tinkers** (Synapse Springs / Phase Fingers). Shown only if you have the profession and the enchant.
*   **Custom spells** — add any ability by its spell ID.

## The icons

Each icon has three states:

*   **Ready** — bright icon.  
    ![Ready](https://media.forgecdn.net/attachments/1775/873/image003-png.png)
*   **Active** — bright + pulsing glow + green timer (its buff is up).  
    ![Active](https://media.forgecdn.net/attachments/1775/875/image001-png.png)
*   **Cooldown** — greyed out + cooldown sweep + amber timer.  
    ![Cooldown](https://media.forgecdn.net/attachments/1775/874/image002-png.png)

A small white number in the corner shows **stacks** (e.g. Tigereye Brew charges) while the source is idle.

## Setup

For most sources there's nothing to do — equipped trinkets and profession enchants are detected automatically, and their buff IDs / cooldowns are filled in from a built-in database.

Open the options with **`/bct config`** (or ESC → Options → AddOns → Burst Cooldown Tracker) to:

![Config](https://media.forgecdn.net/attachments/1775/872/screenshot-2026-07-06-093126-png.png)

*   toggle tracking per source,
*   fix a **Buff Spell ID** or **Hidden CD** if auto-detection was wrong,
*   show the **buff's icon on the bar** instead of the item / gear icon (per source),
*   add **custom spells** — type a Spell ID, or **pick an ability from your spellbook** (a scrollable list of your cooldown abilities),
*   set the **bar icon size** and **anchor / grow direction**,
*   group items that share a slot (e.g. on-use trinket + Synapse Springs).

The **Buff Spell ID** and **Stacks Buff ID** fields accept **several IDs separated by commas**. Use this when the same ability appears under a different spell ID by context — e.g. _Tigereye Brew_ stacks are `1247279` in the world but `125195` on arena, so enter `1247279, 125195`.
![several IDs separated](https://media.forgecdn.net/attachments/1788/107/screenshot-2026-07-12-094807-png.png)

Settings are saved **per character**.

## Slash commands

| Command                 |Action                                                               |
| ----------------------- |-------------------------------------------------------------------- |
| <code>/bct</code>       |show / hide the bar                                                  |
| <code>/bct config</code> |open the options panel                                               |
| <code>/bct size &lt;n&gt;</code> |bar icon size (16–128)                                               |
| <code>/bct lock</code> / <code>/bct unlock</code> |lock / drag the bar                                                  |
| <code>/bct reset</code> |reset this character's settings (reloads UI)                         |
| <code>/bct scan</code>  |print equipped trinkets, enchant IDs and current buffs (diagnostics) |

## Notes

*   Tracks your **own** cooldowns only.
*   Proc trinkets / embroideries have no cooldown API, so their "hidden CD" is an estimate timed from the proc — correct it in the options if needed.