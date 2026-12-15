# Previewing head aim and spatial audio

Open **Stages**, open a stage and choose the cube in the toolbar for **3D Stage Preview**.
You can also select a creature and choose **Preview Head Aim & Audio in 3D**.
The sheet works on a copy of the layout, including unsaved edits. It never starts playback
on the server, sends servo commands, or saves its experiments.

## Before a shoot

1. Treat the lens as **You**, at (0, 0, 0). Measure each head from that point in metres.
   Looking through the camera, right is +X, higher is +Y and in front is **negative Z**.
   A head two metres in front of the lens has Z = −2. A row at Z = 0 puts the lens
   in the row. Turning the inspection view has no effect on this geometry.
2. Start with **Static aim** and **All face camera**. Choose **Top** and turn on **All rays**.
   Each dashed gold arrow points from a head toward its target. A solid cyan line shows
   the direction the calibrated inputs predict. Check the pan and elevation travel warnings.
3. Choose a **Speaker**. That head aims at the lens. The others aim at the speaker.
   Switch speakers and check the extremes of the row, especially height differences.
4. Try **Move flock back** to preserve spacing, or **Move this block** to change one
   position or heading. Use **Try a joint mapping** to test another input or reverse
   its endpoints. These are temporary. Apply measured positions in the stage editor
   and save there when ready.

## Checking a saved animation

Select a render under **Source**. Scrub, single-step or jump between estimated turns.
Frame numbers start at zero. Playback follows the saved milliseconds per frame.
The cyan ray now follows the stored samples. Moving a block or choosing a different
speaker changes the comparison, leaving the samples intact. A gray block can still be
a target. Check its inspector for a missing track, configuration or frame byte.

Use the rendered layout when present. Otherwise check for a stale layout warning.
Calibration always comes from the current creature record unless locally overridden.
Changing a creature's calibration does not rewrite its old animations. A stage timestamp
alone cannot tell you whether the creature settings changed.

## Listening from the camera

Choose a render with multitrack audio and press **Play**. The first play downloads its
17-channel, 48 kHz WAV. The preview reuses that file while the render stays selected.
Headphones make it easier to hear where each voice sits. The listener stays at **Camera · You**
as you orbit. The same head tracking preference applies here as in Spatial Stage.

- Move a block or the whole flock during playback. Each voice follows its block. Select
  a head to check its channel and gain. The **Speaker** picker changes the aim comparison
  only. It never reroutes a voice.
- Use the speaker button and volume slider to adjust the local mix. Voices use channels
  1–16, with stage gain, mute and reverb. Music stays centered on channel 17. If the
  snapshot omits a channel, the preview looks it up by creature ID in the editor.
  Missing or conflicting assignments are skipped and flagged.
- Scrubbing, stepping, jumping between turns or changing speed pauses playback. Press
  **Play** to resume at that frame. At ½× and ¼× the entire mix slows and drops in pitch.
- Motion follows the WAV position after accounting for buffered samples and reported
  output latency. A short or unavailable soundtrack leaves the remaining motion on
  the animation clock. If the WAV is longer, playback ends with the animation.

**Workbench example.** Mango was at X = +0.715 m, Z = +0.065 m with yaw 0°. His own
line needed +95.2° of pan against a ±55° range. In Outtro Part 2, frame 810 (16.20 s),
his pan byte was 249, equivalent to +52.4°. Moving the row 2 m toward −Z in a static
preview reduces the request to +20.3° and predicts byte 173 (+19.6°). This illustrates
the effect of distance. Use the real lens position for the final layout. Moving the row
together leaves the bearings between birds unchanged.

## How to interpret a miss

- **Geometry.** The server's `src/model/Stage.h` and `src/server/voice/GazeTrack.cpp`
  define yaw 0° along +Z and +90° along −X. Relative pan is
  `wrap(atan2(−Δx, Δz) − yaw)` in degrees. Elevation uses `atan2(Δy, hypot(Δx, Δz))`.
  A camera behind the head or a mirrored yaw can exhaust the joint's travel.
- **Calibration.** The server resolves each gaze input by name to its zero-based
  `inputs[].slot`. The slot indexes a decoded track frame directly, independent of
  channel offset, joystick axis and input order. The signed endpoint sweep maps bytes
  0…255 to degrees. A reversed sweep is valid. The static reference uses the server's
  tanh soft limit and byte rounding. Even reachable targets can show an angular gap.
- **Timing.** `JobWorker.cpp` builds turns from mouth activity and merges roughly
  400 ms of silence. The debugger estimates those spans from finished mouth bytes
  using the named mouth input or fallback slot. This estimate can differ from the
  original lip-sync stream. The server can ignore a transition, delay it, overshoot,
  drift or start settling before the last word ends. A gold ray describes the
  comparison target, not a record of which stochastic decision the server made.
- **Motion.** `SpeechTrackBuilder.cpp` combines idle and speech loops with pan,
  elevation and cock. Speech can own cock while talking. Roll leaves the sightline
  unchanged. The debugger uses the final bytes returned by `GET /api/v1/animation/{id}`
  through `CreatureServerClient.getAnimation`. This is commanded head motion. Servo
  lag, mounting offsets, body lean and stand rotation require physical calibration
  before they can be included reliably.

## Useful follow-ups

- Compare two renders at the same frame after a layout change. Plot signed pan,
  elevation and mouth bytes together to distinguish a timing problem from a scale issue.
- Add a whole-stage reachability table with a column for the camera and one per speaker.
  Highlight impossible bearings before committing to a render.
- Capture measured axis pivots and the stand-to-neck hierarchy per rig if physical heads
  still differ from the byte replay. Keep those dimensions separate from gaze calibration.
