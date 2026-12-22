# QuestieDB Tree

Every quest in the game as one node-based unlock tree, in the spirit of Minecraft's
advancements screen. Built for **WoW Forever** (Interface 16001) and fed entirely by
the **QuestieDB** addon, which is a required dependency.

Open it with **`/qdt`** (or `/questietree`), or click the **QuestieDB Tree** launcher
in Bazooka, Titan Panel or any other LibDataBroker display.

## Using it

- **Drag** to pan, **scroll** to zoom toward the cursor, scroll all the way out to see
  the whole game. **Fit all** returns to that view.
- **Click** a quest to trace its chain; **right-click** empty space clears it.
- **Right-click** a quest (in the tree, the quest log panel or the sidebar) to copy its
  Wowhead link.
- **Search** by name or quest ID. Results are listed twice: for the selected zone and
  for all zones. Click one to jump to it, switching zone if needed. Enter steps through
  the selected zone's matches, Escape clears.
- Quests flow left to right: whatever unlocks a quest is to its left. Chains are
  grouped into a block per zone, with professions in their own **Skilling** section.
- The sidebar shows what a quest unlocks and what it locks out, plus where to pick it
  up. Click a location to open the world map with a marker on the spot (and a TomTom
  waypoint, if TomTom is installed).
- The **quest log panel** on the left follows your log live. Click an entry to jump to
  it in the tree.

Border colours: green completed, muted green superseded (you can never take it now),
yellow in your log, blue available, grey locked, dark red not for your race or class.
Click a legend swatch to pick your own colour; right-click it to reset.

## Commands

```
/qdt                 open or close the window  (also /questietree)
/qdt <name or id>    open it and jump to that quest
/qdt rebuild         discard the cached graph
/qdt build           rebuild now and print the graph size   (debug)
/qdt status          count quests by status for this character (debug)
/qdt help
```

## Building a release

Libraries (LibStub, CallbackHandler-1.0, LibDataBroker-1.1) are not committed. The
[BigWigs packager](https://github.com/BigWigsMods/packager) pulls them in from
`.pkgmeta`. To run from a working copy, put those three libraries under `libs/`.

## Tests

```
sh tests/run.sh      # needs lua5.1
```

The tests run outside the game: graph building, status logic, layout, and a UI smoke
test against a stub widget layer. The smoke test catches nil calls and broken wiring,
not visual problems.

## Notes

- Only Forever is supported. QuestieDB's quest data is read through its public
  `GetLibQuestieDB` contract, version 7 (QuestieDB 1.1.16 or newer). When an addon
  publishes corrections to QuestieDB, the tree rebuilds itself. With an older QuestieDB the
  addon says so in chat at login and stays off.
- Race masks above 32 bits (the Skyborne races) are handled without the client's
  32-bit `bit` library.
- The first open builds the graph and layout across several frames behind a progress
  bar rather than freezing the client.
