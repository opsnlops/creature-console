# Listening to the birds from somewhere else

Tracking issue: [#349](https://github.com/opsnlops/creature-console/issues/349). Builds on the
[RTP relay](rtp-audio-relay-plan.md).

The Spatial Stage plays the birds live through the relay. This work makes that dependable over a
VPN, and adds a mono output so a roomful of people can listen on one speaker.

## Using it

1. Connect the VPN. Open **Spatial Stage** and choose **Live via Relay**.
2. Set **Connection** to **Away from Home**. If the sound still breaks up, stop, choose
   **Rough Connection**, and start again.
3. Set **Output**:
   - **Spatial** for headphones. Each bird sits where it stands on the stage.
   - **Mono** for a single speaker, a shared earbud or a hearing device. Every bird plays at its
     stage gain, in both ears, with no distance or room effect. You can switch while listening.

| Connection | Extra delay | For |
| --- | --- | --- |
| At Home | none | Hearing the Mac or TV in step with the birds in the room |
| Away from Home | 0.4 s | A VPN over decent Wi-Fi or cellular |
| Rough Connection | 1.5 s | Bad Wi-Fi, a moving car |

These choices belong to the device. They are not saved in the stage, which everyone shares.

## How it works

**Mono** is mixed in the sample domain as audio is queued (`SpatialMonoDownmix`). The mix goes
down the non-positional path the music already uses. The audio graph doesn't change, so switching
is safe during playback. Peaks are rounded off rather than clipped when several birds talk at once.

**The cushion** delays the start of playback, and packets wait in the jitter buffer. The render
queue stays short. Making the render queue deeper would be wrong: it would decode a moment of music
before the creature lanes for that moment had arrived over TCP, and drop their words.

- With a cushion, playout is timed from packet arrival. RTCP sync only matters beside the real birds.
- If the cushion runs dry, playback waits and builds it up again.
- If playback falls more than a second beyond the cushion, it skips ahead. This also fixes a bug:
  a stall longer than the 64-packet jitter buffer used to silence the rest of the stream.
- The server uses new SSRCs for every playback, and the jitter buffer drops unplayed packets when
  the SSRC changes. `SpatialPlaybackGenerations` holds the next playback until the current one has
  finished, so the cushion never clips the end of a line.

**Reconnecting.** The first connection still fails immediately, because that usually means a wrong
address. Once connected, a lost relay is retried until you press Stop, backing off to 5 s. TCP
keepalive notices a dead tunnel in about 11 s.

**Output changes.** `AVAudioEngine` stops when the output hardware changes. The live source now
restarts it. On iPhone and iPad, audio continues with the screen locked and resumes after a call.
Disconnecting headphones stops listening, so the birds don't start talking out loud in public.

## Out of scope

Authentication on the relay (it trusts the LAN and the VPN), lock-screen controls, and applying
Mono to dialog auditions, where the point is to check the spatial mix.
