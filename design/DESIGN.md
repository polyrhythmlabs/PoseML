# Adjust Dance design rules

Locked 2026-12-29. Working references: `balanced.html` (gameplay), `results.html` (results and replay), `home.html` (home, learning, ready). Open them in Chrome.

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
2. **Built 2026-12-29, checked in the simulator only.** **Results and replay** (`results.html` → `ResultsView.swift`, `ReplayView.swift`). `Comparison` already keeps both videos and pose tracks in sync. Replay is its own screen. Remove the ShareLink. With nothing saved, the headline is the best streak, not "New best".
3. **Built 2026-12-29, checked in the simulator only.** **Home, learning and ready** (`home.html` → `HomeView.swift`, `LearnView.swift`, `ReadyView.swift`). Photos only. The app is renamed Adjust Dance.

Waiting on a person with a phone: a live dance (framing check, follow camera, ribbons, tracking speed, "camera to pose"), and the tuned values from the effects gallery, which become the defaults in `Look.swift`.

### Notes from step 1

- `StageView` draws the game, `StageEffects` holds the streak and rating state, `Look` holds the tunable strengths. `StageButton`, `StageCard` and `StageIconButton` in `GameView.swift` are the button and card styles to reuse.
- State read only inside a `Canvas` closure doesn't trigger a redraw. Read it in the view body and pass it in.
- The effects gallery is hidden from the app: `scripts/deploy-dance.sh -- -gallery`. `DevTools.swift` also has `-stills` (hold exact moments for screenshots) and `-dance` (play the first routine with its own video as the player).
- `ResultsView` already takes `flipped`, so both dancers match what was on screen during the game. Replay must too.
- In the simulator there is no camera, and if the Mac's lid is closed AVPlayer stays at 0 because the audio clock isn't running.

### Notes from step 2

- `RunSummary` (PoseMLKit, tested) decides the streak, the three best and weakest moments and the timing line. Picks are at least 2.5 seconds apart, and Perfect moves are never offered for practice. The timing line is left out when there's too little to judge or the player drifts both ways.
- Four or five stars get full lights; three or fewer get the gentler ones. Under three in a row, the headline is "6 of 53 moves landed" instead of a streak.
- `StageParts.swift` holds the drawing shared by the game, results and replay. `DancerPanel` is one recorded dancer in a lit room; `Comparison` plays both videos in step, with loops and highlights.
- A view that only reads an `AVPlayer`'s time needs the frame's date passed in, or SwiftUI skips the redraw.
- To look at the results without dancing: `-results great|rough|missed`, and `-hold <seconds>` to stop the reveal at a moment.

### Notes from step 3

- `MoveScout` (PoseMLKit, tested) finds moves while the video is still being tracked, with the same rules as the finished `Choreography`. On the sample both find 53.
- `Choreography.parts` (tested) makes the cuts. The halves meet on the eight-count nearest the middle; Big finish is exactly the last 12 moves. Under 8 moves there's only the full routine, and Big finish is left out when the second half is already that short.
- `Routine.only(part)` is what gets danced or scored: the part's moves with their own ids and times, plus the stretch of video to play, from 2 seconds before.
- The preview plays with sound but respects the silent switch. The full routine's preview starts a quarter of the way in.
- With one person in the video, tracking starts as early as they're seen, so learning runs through the video in order. In a group it starts from the moment tapped, goes to the end, then backwards from there.
- Closing the results goes back to Ready, so another part can be danced; the X there goes home and forgets the video.
- Videos are copied to `tmp/Session`, deleted when finished with, and the folder is emptied at launch.
- `TrackingScreen` (learning and scoring a video) scales frames on the CPU: doing it on the GPU made tracking several times slower in the simulator.
- Don't open a full screen cover straight after the Photos sheet: it gets the wrong safe area and appears twice.
- To look at it without Photos: `-learn sample`. `-part secondHalf` works with the other test options.
