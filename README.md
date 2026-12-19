# NeoScan



Open the game's map and the NeoScan panel comes up next to it, with the minimap on screen the whole time:

- **Wide scan** from the panel, and filter what the game's own Wide Scan list shows, as filterscan did.
  Tick names under **WATCH** instead of typing them. Filter words (part of a name, an index, or a hex index)
  still work too.
- **Every mob in the zone**, read from the game's own zone file. Custom mobs are included as well: names you add,
  and names a wide scan finds that aren't in the zone file (mobs the server spawns itself).
- **HELM points** (Harvesting, Logging, Mining, Excavation, Clamming) are recorded as you pass them, shortened
  names too ("Excav. Point", "Harv. Point"). They sit at the top of the zone list with their own WATCH ticks.
- **Placeholders:** right-click a name, or one of its spawns, and pick **Placeholder for...**. Placeholder names
  get a flowing colour effect and *(PH NM name)* after them.
- **NMs** stand out in their own colour with an NM tag. If MobDB is installed, NeoScan already knows which names
  are NMs. Otherwise, mark them yourself.
- **Track** anything: a mob name, a single spawn, or a kind of HELM point. Tracked things show on the **minimap**,
  the **big map** and the **compass**. Tracked mobs in view get a **marker over their nameplate** (pick its shape in Settings > Over the game), and tracked HELM
  points that are up get a diamond with their letter over the spot.
- **Big map:** a window with the zone's in-game map behind everything NeoScan knows: you, your party and alliance,
  tracked mobs and HELM points, everything the last scan found, and a mob's habitat.
- **Habitats:** every mob you see leaves a mark where it stood. The big map's Habitats list fills in the area each one has been
  seen in, so you can look up where something spawns. Only the outline is kept: marks inside the area are forgotten.
  Habitats are kept for good, for every zone, and can be looked at from anywhere on the big map. Reset them in
  Settings > Habitats (this zone, or every zone).
- **Pins:** mark any spot yourself. Right-click the big map, "Drop a pin here" (or `/nscan pin [name]` where you
  stand). Each pin has a name, a colour and an icon (right-click it to change them). Pins show on the minimap, the
  big map, the compass, and over the game when in range. Pins are kept in **sets**: tabs along the big map's top
  left ("1", "2"..., **+** for a new one; right-click a tab to name, colour or delete it), one set showing at a time.
  **Guide me here** draws a smooth curved line on the ground from you to the pin, with dots gliding along it. Where the zone has a navigation mesh (almost all do) the line follows a
  walkable path round walls and along the ground; elsewhere it's a straight line at your height. The path shows on
  the minimap and big map too, and is worked out again as you move. `/nscan nav` says how it's going.
- **Incursions** (CatsEyeXI Crystal Warrior Incursions): in an incursion zone the big map gets an **Incursion** tab
  with every phase (kills, monsters, boss and where it is, optional objectives), from bg-wiki's page. It follows the
  chat: the incursion beginning, the phase, and counts like 12/20 (or it counts the phase's kills itself). The
  minimap shows `Incursion P2: 12/20`. When the kills are done it can guide you to the boss, and when a phase is done
  to the next rallying point (switches in the tab). Places come from the page's grid squares; **Here** sets one to
  where you stand when the square is off. Incursion lines from the chat are kept in
  `config\addons\neoscan\incursion_chat.txt`. `/nscan inc` does it all by hand.
- **Training regimes** (Field Manual / Grounds Tome): pick a page and NeoScan reads the book's list from the chat
  and ticks its targets (track & scan) in the training area while the regime lasts; families ("members of the bat
  family") tick every name in the zone that fits, and each member that counts is learned. The big map's **Regime**
  tab shows the area, its status, each target's count, and the last rewards (EXP, gil, tabs, CP...); the minimap
  shows `Regime 3/7`. "Review training regime" at the book brings it up to date. Lines are kept in
  `config\addons\neoscan\regime_chat.txt`. `/nscan regime [clear|tick]`.
- **Nearest:** a pill on the big map that guides you (the line on the ground) to the nearest tracked target, follows
  it, and moves on to the next nearest the moment it's defeated. It switches when another target becomes clearly
  closer (10 yalms nearer and under two thirds as far), except from the one you're fighting, and skips mobs someone
  outside your party has claimed. Ticked HELM points that are up count as targets
  too (until they're gathered). It stays on through incursion phases. `/nscan hunt`.
- **Party:** party and alliance members show on the maps at any distance in the zone (NeoScan asks the server where
  they are, as the game's own map does; it learns how from the game the first time you open `/map`). Right-click
  one on the big map, or **Guide** in the Pins tab, and the line follows them. `/nscan follow <name|off>`.
- **Incursion bonus objectives** ("Defeat 5 War Lizard", "Defeat Venomous Bee at (K-11)", "Find the hidden chest")
  are tracked with their count and time left, in the Incursion tab and under the minimap. The bonus target is the
  target until it's done or its time runs out: you're guided to the place the server names, and Nearest goes for it
  before anything else (Incursion tab: **Bonus target first**).
- **Training regime rewards:** the Regime tab also shows the last rewards, this session's totals (with a Reset), and
  any prowess gained in the zone. Targets whose quota is met are unticked until the regime starts over.
- **Time remaining:** when an instance or event says in the chat how long you have (incursions, Limbus, Dynamis,
  Abyssea's visitant time, extensions included), a countdown shows under the minimap.
- **Abyssea lights:** in Abyssea, your lights show under the minimap as numbers in their lights' colours, between
  bars, in the game's order (pearlescent, ebon, golden, silvery, azure, ruby, amber); hover one for its name.
  They're exact once the game reads them out (resting with /heal, or the Conflux Surveyor). Each "body emits a
  feeble / faint / mild ... light" since then is added by its strength (a feeble azure, ruby or amber is 8, a faint
  one 16; a faint pearlescent 5) and marked `~`. `?` is a light not read out yet. Leaving Abyssea sets them to 0.
- **Floors:** in zones with floors (more than one map), tracked mobs and habitats above or below you are dimmed with
  a small arrow, or hidden (settings: Map > Above and below you). One-map zones' hills don't count. Mobs go by where they were last seen up close; habitats learn the heights mobs are seen at.
- **Rounded habitats:** habitat areas are drawn with smooth curved outlines (switch in Settings > Habitats).
- **Chimes:** one sound when a tracked placeholder comes into view, a brighter one for a tracked NM.
- **Controller:** wide scan with a button of your choice, and the whole big map , with a button legend in its corner.
- **Placeholder timers:** a ticked placeholder gets a 5-minute countdown from when it was last defeated (seen dying,
  or a kill in the chat), after its NM's name on the spawn's row and on the mob's row, then **Due** in green until
  it's seen up again (or an hour passes); kept between sessions. The countdowns also show under the minimap
  (soonest first, up to 4; Map > Under the minimap > Placeholder timers).
- **Party in the list:** your party and alliance members in the zone head the mob list. Tick one to track them (the
  compass, a marker over them on screen, a pulsing ring on the maps), click the dot for their own colour, click the
  name to be guided to them (right click or X for the menu).
- **Keyboard shortcuts:** set a key (with Ctrl, Alt or Shift if you like) for the big map, wide scan, the minimap,
  Nearest, dropping a pin, stopping the guide line, the compass, markers and the settings (Settings > Keyboard
  shortcuts). They do nothing while you type in the chat.

## Install

Copy the `neoscan` folder into `Vanacore\addons\ashita\`, then `/addon load neoscan`.

## The minimap

- **HELM points (circles):** bright with a pulse when up now, dimmer when probably up (up when you were last in range),
  faint when not there, and hollow when not checked yet this visit.
- **Mobs (diamonds):** filled with a white edge when in view, with a ring pulsing round NMs and placeholders.
  Hollow and fading when shown where the last wide scan saw them.
- Something off the edge gets an arrow with its distance. Hover any marker for details. The mouse wheel zooms.
- Under the map: the zone, your grid square (e.g. (K-9)), Vana'diel's day and time with the weather, and the
  nearest tracked mob in view (NMs and placeholders first), or otherwise the nearest HELM point that's up.
  The weather shows once it has changed or you have zoned since NeoScan loaded.
  **Above the map instead** (Map tab, Under the minimap) puts these lines on top; the map stays put and the lines
  grow upwards from it.

HELM points show on the minimap where they're tracked: tick WATCH on a HELM row in a zone, or switch a kind on for
**every zone** in the Map tab.

## The big map

Open it with the button in the minimap's corner, the controller button you set in Settings, or `/nscan bigmap`.
The background is the zone's own in-game map, read from the game's DAT files (your XIPivot HD map packs when installed).
Drag to move and use the wheel to zoom. **Follow** keeps you in the middle. **Names**, **Party**, **Scan**
and **Habitat** switch layers on and off. Zones with more than one map get floor buttons.
**Zone** lets you look at any other zone's map (type to search). There the list shows the habitats saved for that
zone: click one to show it, and **Habitat** shows the rest faintly. **Back** returns to your own zone.
In your own zone the same list is the **Habitats** tab beside Mobs and Results. Hover the map to see whose area
you're pointing at; right-click a name to forget it.
With a controller (a legend in the map's corner shows what each button does there):

| Button | On the map |
| --- | --- |
| Right stick | Moves a crosshair (the pointer). Pushed against the map's edge, it pans. |
| A | A pin at the crosshair, or guide to the pin / party member / incursion point under it. **Hold** on a pin (or an incursion point) to pick it up and carry it with the stick. |
| X | Options for what's under the crosshair (as a right click), opened there. |
| D-pad | Up / down zoom in / out; left / right switch pin sets. In lists and menus it moves. |
| LB / RB | The row of toggles above the map / the mob list beside it. Up from the list's first row reaches the controls above it. |
| Y / B | Re-centre / back out (menu, list), then close the map. |

The right stick doesn't reach the game while the big map is open (the camera stays put). In the list: D-pad up / down
picks a row, left / right picks WATCH, COLOR or the name; **A** ticks / unticks, **X** opens the row's menu.

## Over the game

- **Markers** over tracked mobs in view, in their colour, tagged NM or PH.
- **Compass** along the top of the screen: N / E / S / W where the camera faces, with a dot for each tracked mob.
  The closer it is, the bigger the dot. Dots are hollow when the mob is only known from a scan. Size, place, field of
  view and dot range are in Settings.

## Nyzul Isle

The game has no map of Nyzul Isle, so NeoScan draws one as you go, on the minimap and the big map:

- **The floor's walls**, for whichever of Nyzul's six layouts you're on, and its **doors**: blue until the game says
  whether they're open (open ones go, closed ones turn to wall).
- **Your path** this floor, where you arrived, the **Rune of Transfer** (it pulses green once the objective's done) and
  the **lamps**, lettered A, B, C... the same letters for everyone in the party.

Under the minimap: the floor and its **objective** (green once complete), what to do next, the Archaic Gears' rule, and
any penalties or restrictions. The run's **time remaining** counts down too, and penalties take time off it.

The objective's targets are **tracked** for you, like an incursion's (markers, compass, Nearest):

| Objective | Tracked |
|---|---|
| Eliminate all enemies | Every enemy on the floor (not Archaic Gears) |
| Eliminate the enemy leader | The leader |
| Eliminate specified enemies | The families it can be, then just the one that checks *Impossible to gauge* when you /check it |
| Eliminate specified enemy | The one ordinary mob that checks *Impossible to gauge* (/check them to find it) |

Once the objective's complete, the **guide line leads you back to the Rune of Transfer** (stop it and it stays off
until the next floor).

All of this is under Settings > Nyzul Isle. The layouts and the know-how come from **NyzulMap** by fencedin (see
Credits).

## Wide scan

Every scan NeoScan sends (panel, controller, command, auto) is limited to once every 10 seconds. The minimap pulses
when a scan goes out, including the game's own Wide Scan.

## The big map's list

Beside the big map (the **List** button shows or hides it):

| Part | What it does |
| --- | --- |
| **WIDE SCAN** | Asks for a wide scan, the same request the game's Wide Scan sends (once every 10 seconds). |
| **Filter** switch | Turns filtering of the game's Wide Scan list on or off. With nothing ticked, the list shows everything. |
| **Mobs** | HELM points first, then mobs. WATCH tick: track it (maps, compass, markers) and show it in wide scan, both at once; a dot means only one of them, or only some spawns (right-click the name for just one). **Clear** (click twice) unticks everything in the zone. COLOR: its colour on the maps, compass and markers (click to change; a ring means you picked it). Click a name to see its spawns or recorded points; right-click for placeholder, NM, habitat, **marker colour** and so on. The search box finds names and spawn IDs (e.g. `1A3`), several at once separated by commas (`crab, 1A3, bat`). Add custom mobs at the bottom. |
| **Results** | What the last scan found, nearest first, with level, distance and direction. |
| **Habitats** | Every mob seen in this zone. Click one to show its area strongly (the rest are faint); right-click to forget it. |

The big map opens by itself while the game's map is open (and closes with it), or any time with `/nscan`.

## Settings

`/nscan config` (or the gear on the big map) opens the settings window: **Map** (minimap and big map) and **Settings** (wide scan, NM and placeholder looks, markers and compass, controller).

## Commands

| Command | What it does |
| --- | --- |
| `/nscan` | Show or hide the big map with its list (`/neoscan` too) |
| `/nscan config` | The settings window |
| `/nscan scan` | Wide scan now |
| `/nscan filter crab, 10C` | Filter words as in filterscan. `/nscan filter` alone clears them. |
| `/nscan track <name>` / `untrack <name>` | Track a mob in this zone (part of its name) |
| `/nscan add <name>` / `remove <name>` | Custom mobs |
| `/nscan ph <NM name>` | Your target is a placeholder for that NM. `/nscan ph` alone clears it. |
| `/nscan nm` | Mark your target's name as an NM (again to unmark) |
| `/nscan map` | Show or hide the minimap. `map lock`, `map rotate`, `map zonemap`, `map range <y>`, `map size <px>`, `map info` |
| `/nscan compass` / `marks` | Compass, nameplate markers on or off. `compass debug` shows what it reads; `compass mirror` if east and west come out swapped |
| `/nscan map dat` | What was read from the in-game map's DAT (if the big map has no background) |
| `/nscan habitat forget <name>` | Forget a mob's habitat here (`habitat forget zone`: all of them) |
| `/nscan helm list` | HELM points known in this zone |
| `/nscan helm forget` / `helm forget zone` | Delete the nearest recorded point, or every point in this zone |
| `/nscan helm alias <type> <name>` | Count NPCs with another name as a HELM type (custom servers). `helm alias list` / `clear` |
| `/nscan helm debug` / `/nscan debug` | Troubleshooting: gathering-point NPCs in view, and scan positions vs the client |
| `/nscan pin [name]` / `pin guide` / `pin list` / `pin clear` | Pins where you stand, guiding, listing, clearing (this zone, the set showing) |
| `/nscan nav` | How the walkable path (navigation mesh) is doing |
| `/nscan hunt [on\|off]` | Guide to the nearest tracked target, then the next |
| `/nscan follow <name\|off>` | Guide to a party or alliance member (the line follows them) |
| `/nscan regime [clear\|tick]` | The training regime: its targets and last rewards |
| `/nscan inc [start\|stop\|phase N\|next\|kill N\|guide]` | Incursions by hand |
| `/nscan reset pos` / `reset all` | Put the panel and minimap back, or reset every setting |

## Files

- `config\addons\neoscan\zones.lua`: custom mobs, placeholders, NM marks, and WATCH ticks (scan / track) per zone.
- `config\addons\neoscan\points.lua`: recorded HELM points.
- `config\addons\neoscan\habitat.lua`: where each mob has been seen (the outline of each area, for every zone).
- `config\addons\neoscan\navmesh\<zone id>.nsn`: the navigation meshes for walkable paths, made from
  LandSandBoat's xiNavmeshes (GPL-2.0) with `tools\navconvert.py` (see the LICENSE there).
- `config\addons\neoscan\pins.lua`: your pins, in their sets.
- `config\addons\neoscan\incursion.lua`, `regime.lua`: incursion places you moved, the training regime you're on.
- `config\addons\neoscan\lights.lua`: your Abyssea lights, per character.
- `config\addons\neoscan\incursion_chat.txt`, `regime_chat.txt`, `lights_chat.txt`: the chat lines they read (for fixing the wording).
- `addons\neoscan\data\nyzul_layouts.lua`: Nyzul Isle's six floor layouts, from NyzulMap (GPL-3.0).
- `addons\neoscan\sounds\ph.wav` and `nm.wav`: the chimes. Swap in your own 16-bit WAVs if you like.
- `addons\neoscan\images\map_fade.png` and `map_arrow.png`: the minimap's soft-fade backdrop and the player arrow,
  from YunaUI (GPL-3.0).
- `addons\neoscan\fonts\texgyreadventor-regular.otf`: the map font, TeX Gyre Adventor by GUST (GUST Font License,
  see `GUST-texgyreadventor.txt`).
- Both are shared by all your characters. Settings such as positions and colours are saved per character.

## Credits

- **filterscan** by atom0s (Ashita, GPL-3.0): the wide scan filter and reading the zone's NPC list.
- **YunaUI** by YunasXI (GPL-3.0): the look, the minimap's soft-fade backdrop and player arrow, and the map-table and floor lookup.
- **boussole** by loonsies: the approach of reading the game's own map table.
- **XIUI / HXUI**: how to tell the map is open.
- **targetlines**: putting game-world positions on the screen (the nameplate markers).
- **ubermap**: reading the controller through Ashita.
- **MobDB** (optional): NM flags and levels, read from its data folder when it's installed.
- **trainmon** by onimitch: the wording of the training regime lines in the chat.
- **TeX Gyre Adventor** by GUST (GUST Font License): the map font, the same one YunaUI uses.
- **xiNavmeshes** (LandSandBoat, GPL-2.0): the navigation meshes behind the walkable guide path (see NOTICE).
- **NyzulMap** by fencedin (GPL-3.0): Nyzul Isle's floor layouts (walls from Sylph.Ketsui's maps, positions from ApRadar)
  and what it learnt about the floors' objectives, leaders, families, lamps and doors (see NOTICE).

## License

AGPL-3.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
