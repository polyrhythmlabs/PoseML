# Adjust Dance design rules

Locked 2026-12-29. Working references: `balanced.html` (gameplay), `results.html` (results and replay). Open it in Chrome.

**Principle:** the video is the show. The game lights the room; it doesn't recolour or cover the dancer.

## Demo scope

Choose a video from Photos, dance it live or score a video of yourself, results, replay, back to home. Nothing is saved between sessions: no library, best scores, files import or sharing.

## Colour: one job each

| Job | Colour | Values |
|---|---|---|
| Room, pose timeline | Violet | `#160934` shade, `#1B0D3A` base, `#B7A3E2` upcoming pose, `#54407C` past pose |
| Score, stars, ratings | Yellow scale | Miss `#A092C4`, OK `#E2D8CC`, Good `#FFEEBE`, Great `#FFD978`, Perfect `#FFBA38`, gold move `#FFD648` |
| Lights; left/right on the skeleton | Pink and blue | `#FF78B0` screen left, `#58D3F2` screen right |
| Wrist ribbons | Warm white | `#FFFAF2` at 60%, faint violet edge |
| Text on video | Cream | `#FFF0CF` |

## Gameplay

- **Room:** dims with the combo (full effect at 10 in a row) around a soft spotlight that follows the dancer. A miss brings the room lights back up.
- **Ratings:** top left under the score. Bigger as they get better (56 to 90 pt on a 390 pt wide screen); a gold move gets a sweeping shine.
- **Ribbons:** an effect, not a score. Fade in and out around gold moves, and flash at every tenth hit in a row. No dots on the hands.
- **Pose timeline:** always at the bottom, built from the routine's real key poses.
- **Skeleton:** a toggle, off by default.
- **Flip the video:** a switch on the start and pause cards, off by default and not remembered. It reverses the choreo and everything drawn from it (skeleton, ribbons, pose timeline). Scoring works out for itself whether you mirror the dancer, so it needs no setting.
- **Views:** tap the small video to swap. Labels are "Choreo" and "Me". Choreo leads live; Me leads in replay.
- **Type:** Big Shoulders Display 900 for score, ratings and labels.
- **Reduced motion:** no moving beams, beat pulse or word scaling.

## Home and learning

Working reference: `home.html`.

- **Home:** the logo, "Adjust Dance" (a pun on Just Dance), on two lines at 68 pt, bottom left above the button. The lights have the rest of the screen. A pink copy and a blue copy slide together horizontally once on opening and become cream, then stay still. No caption for now. One button: "Choose a video", straight to Photos. Behind it, four soft pink and blue lights sweep slowly at different speeds.
- **Learning:** the skeleton tracks the video while each pose found drops into a row and the count climbs.
- **Ready to dance:** the routine is split automatically into Full routine, First half, Second half and Big finish (last 12 moves), cut on eight-counts of its moves. Tap or swipe to preview a part, then "Dance it live" or "Score a video".

## Results

- **Reveal, about 3 seconds, tap to skip:** dark room, score counts up from its gameplay spot, each star flashes the edges pink and blue, then the lights come up. A weaker run gets gentler lights and no celebration.
- The player's three best moments loop at 75% speed behind the score.
- **Four groups, evenly spaced:** headline and streak; move strip and tally; "Practise these next"; buttons.
- **Practise these next:** the three weakest moves. Tapping one loops it in the replay at 50%.
- No share button for now (the current app has one; remove it).

## Replay

- "Me" is the main view. Pose timeline, then the move strip, then controls: play, speed (100/75/50%), skeleton, side by side, loop.
- **Move strip:** 10 to 12 pt tall, muted, one segment per move in its rating colour. It's also the scrubber, with a touch area about 14 pt taller on each side.
- Stopping a practice loop returns to 100%.

## Open for the app build

- Live pose delay: measure "camera to pose" on the phone, then choose between holding the video to match and an instant mirror without ribbons or skeleton.
- The live main view needs a follow camera that doesn't look ahead.

## Build plan

The mockups are the reference for look and timing; read them before writing each screen. The app is `ios/DanceApp` (SwiftUI) on `ios/PoseMLKit`. Scoring stays as it is. `dancer3d.js`, `directions.html` and `stage-video.html` are earlier explorations, not to be built.

1. **Built 2026-12-29, not yet danced live.** **Gameplay** (`balanced.html` → `GameView.swift`, theme in `DanceApp.swift`). Riskiest: effects over live video without slowing tracking. Include an effects gallery that fires any rating, combo or gold move without dancing. Bundle Big Shoulders Display and Figtree.
2. **Results and replay** (`results.html` → `ResultsView.swift`). `Comparison` already keeps both videos and pose tracks in sync. Replay is its own screen. Remove the ShareLink. With nothing saved, the headline is the best streak, not "New best".
3. **Home, learning and ready** (`home.html`, replacing `LibraryView.swift` and `RoutineView.swift`). Photos only. Rename the app to Adjust Dance.

Build steps 2 and 3 next, together with:
- Playing and scoring one part of a routine.
- Showing moves while learning: they are only segmented after the whole video is analysed, so this needs a small pipeline change.
- Restyling the dancer picker for group videos.
- Real logic for what the pages mock: "Your timing is on" and the three best and weakest moments.
- No saving. Best scores are gone. The Routines list still keeps routines on disk; remove that when Home replaces it.

Waiting on a person with a phone: a live dance (framing check, follow camera, ribbons, tracking speed, "camera to pose"), and the tuned values from the effects gallery, which become the defaults in `Look.swift`.

### Notes from step 1

- `StageView` draws the game, `StageEffects` holds the streak and rating state, `Look` holds the tunable strengths. `StageButton`, `StageCard` and `StageIconButton` in `GameView.swift` are the button and card styles to reuse.
- State read only inside a `Canvas` closure doesn't trigger a redraw. Read it in the view body and pass it in.
- The effects gallery is hidden from the app: `scripts/deploy-dance.sh -- -gallery`. `DevTools.swift` also has `-stills` (hold exact moments for screenshots) and `-dance` (play the first routine with its own video as the player).
- `ResultsView` already takes `flipped`, so both dancers match what was on screen during the game. Replay must too.
- In the simulator there is no camera, and if the Mac's lid is closed AVPlayer stays at 0 because the audio clock isn't running.
