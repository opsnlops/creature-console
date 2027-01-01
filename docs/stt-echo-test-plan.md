# Speech to text: TV echo cancellation test

Status: planned 2026-12-29, not run yet. Tracked in
[#355](https://github.com/opsnlops/creature-console/issues/355).

**Question:** if we record the TV's audio directly and a microphone in the room, can software remove
the TV well enough for Whisper to understand April?

This uses parts on hand. It doesn't test the network, PTP, the CM5, or a final microphone.

## Parts

- A Raspberry Pi 5.
- Two Sound Blaster Play! 3 or Play! 4 USB sound cards: one records the TV, one records the
  microphone. Their microphone input is mono. Two cards have
  two separate sample clocks, so they drift apart just as two room nodes would.
- A microphone with a 3.5 mm plug, placed where a room node might go.
- A cable from the receiver's Zone 2 pre-out (RCA) to 3.5 mm.
- The attenuator below, between the receiver and the TV card.

### Attenuator for the TV side

The jack is stereo line level and the card wants a mono microphone signal. This mixes left and right,
drops each by about 40 dB, and blocks the voltage the card puts out to power a microphone:

```text
Zone 2 left  --- 10 kohm ---+
                            +---+--- 10 uF ---> mic plug tip
Zone 2 right --- 10 kohm ---+   |
                             100 ohm
                                |
Zone 2 grounds -----------------+-------------> mic plug sleeve
```

- The capacitor's + side faces the card.
- Leave the plug's ring unconnected.
- Use the card's microphone jack, not the headset jack. Measure which contact carries the microphone
  voltage before connecting the receiver.

## Before recording

1. **Check that the cards can record.** Playback alone isn't enough. `arecord -l` must list both.
   `arecord -D hw:CARD=<name> --dump-hw-params -d 1 /dev/null` shows the channels and rates.
2. **Turn off automatic gain and noise reduction** on both cards (`alsamixer`, F4 for capture).
   Gain that changes by itself ruins echo cancellation.
3. **Set the receiver (AVR-X1700H).** Zone 2 on, input "Source", Volume Level fixed. Start low.
   Connect it only through the attenuator, never straight into the microphone jack.
4. **Set levels.** Peaks around -12 dBFS on both cards at the loudest, with no clipping. Then don't
   touch them.

## Takes

Use the same printed paragraph every time, read from the same seat. Use 48 kHz.

| Take | TV | April | Length | What it shows |
|---|---|---|---|---|
| A | off | reading | 3 min | Best case for Whisper |
| B | on | silent | 10 min | How much TV can be removed, and how far the clocks drift |
| C | on | reading | 3 min | The real test |
| D | on, volume up then down | reading | 3 min | Recovery after a volume change |
| E | Dolby 5.1 or Atmos from a TV app | silent | 3 min | Whether the jack carries it |

During E, check whether the main room still plays in surround.

Record both cards at once. Card names come from `arecord -l`:

```bash
arecord -D plughw:CARD=TVCARD -f S16_LE -r 48000 -c 1 -d 180 c-tv.wav & arecord -D plughw:CARD=MICCARD -f S16_LE -r 48000 -c 1 -d 180 c-mic.wav; wait
```

The two files won't start at exactly the same moment. The analysis finds the offset.

Keep the recordings out of this repository. It is public.

## Analysis (offline)

1. Find the offset between the two files, and how it changes over take B. That is the clock drift.
2. Resample the TV recording to match the microphone's clock.
3. Run an echo canceller with the TV recording as the reference.
4. Run Whisper on the microphone audio before and after, and compare with the paragraph.

Results are numbers, not listening tests.

## What counts as working

Starting guesses, to adjust after the first run:

- **Take B:** the TV is at least 15 dB quieter after cancellation.
- **Take C:** Whisper's word error rate is within 10 percentage points of take A.
- **Take D:** cancellation recovers within a few seconds of each volume change.
- **Take E:** the jack has sound.

A mono reference can't fully describe two stereo speakers. If B or C falls short with a mono input,
repeat with a stereo line input before giving up on the idea.

## Production hardware (April, 2026-12-29)

A purpose-built CM5 carrier with an I2S ADC, kept as close as possible to the character carrier, using
2 GB CM5 modules. This test does not decide its microphones or ADC.

If the test works, repeat it with two PTP-synchronized CM5 carriers and I2S ADCs, with the audio sent
over the network, before ordering the new board.
