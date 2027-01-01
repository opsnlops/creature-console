# Speech to text: Whisper benchmark on the GTX 1070

Status: speed tests done 2026-12-30 (CPU, Vulkan, CUDA). Accuracy, names, silence and heat not tested
yet. Tracked in
[#355](https://github.com/opsnlops/creature-console/issues/355).

**Question:** can the GTX 1070 already on hand turn speech from every room into text quickly and
accurately enough, or does the project need a newer GPU?

## The machine

`fuzzball`, April's workstation, checked 2026-12-30. **It is only for testing this card. It will not be
the audio host.**

- i7-7700K (8 threads), 16 GB RAM, 628 GB free, Debian 13, kernel 6.12.
- GTX 1070 (8 GB), on NVIDIA driver 550.163.01 since the evening of 2026-12-30.
- Secure Boot is off, so the driver module needs no signing.
- It also runs agent-memory, its ChatGPT tunnels, MongoDB, the audio and sACN relays, and Ollama. A
  reboot interrupts all of them.

## Software

- **Driver:** `nvidia-driver` 550.163.01 from Debian 13 non-free. NVIDIA's 580 series is the last to
  support this card, so it works today but has no long future.
- **CUDA:** `nvidia-cuda-toolkit-gcc` 12.4 from the same place, which uses g++ 13. CUDA 13 can't build
  for this card.
- **Engine:** whisper.cpp v1.9.6, built from source for this card. creature-server already uses
  whisper.cpp (v1.7.5, base.en, CPU only). **Don't use whisper.cpp's ready-made CUDA container:** it is
  built with CUDA 13 for newer cards only.

Everything lives in `/local/april/whisper-bench` on `fuzzball`:

- `install-nvidia.sh`: enables non-free and installs the driver and Vulkan build tools. Needs sudo.
  `install-nvidia.sh cuda` adds the CUDA toolkit.
- `build-vulkan.sh` and `build-cuda.sh`: build whisper.cpp for this card. No sudo.
- `speed.py`: the speed and several-rooms tests, for example `speed.py build-cuda small.en 20`.

whisper.cpp's Vulkan build needs only the driver and about 5 MB of tools, while CUDA is another 2.5 GB.
Both were tested.

## Step 1: CPU baseline (no system changes)

Build whisper.cpp for the CPU and run the speed and accuracy tests below. This
gives the number to beat and proves the test script before touching the driver.

Results on the i7-7700K, 4 threads, using whisper.cpp's sample speech clip:

| Model | 2 s clip | 5 s clip | 10 s clip | 4 rooms at once |
|---|---|---|---|---|
| base.en | 0.70 s | 0.72 s | 0.82 s | 2.9 s |
| small.en | 2.6 s | 2.7 s | 3.0 s | 10.7 s |

Neither meets the targets below. Accuracy has not been tested yet.

## Step 2: NVIDIA driver

1. Run `install-nvidia.sh`. A dry run on 2026-12-30 removed nothing.
2. Check that it reports the NVIDIA module as built for every kernel.
3. April reboots, at a time that suits the other services.
4. Check `nvidia-smi`, and that the services came back.

To undo it: remove the `nvidia-driver` and `nvidia-kernel-dkms` packages and reboot, which returns to `nouveau`.

**Ollama will find the GPU after this** and may fill its 8 GB. Stop it during the tests, and decide
later whether the two can share the card.

## Step 3: tests

**The remaining tests use `small.en` only** (decided 2026-12-31). The speed tests also covered `base.en`,
`large-v3-turbo-q5_0` and `large-v3-turbo`.

| Test | How | Measures |
|---|---|---|
| **Speed** | Clips of 2, 5 and 10 seconds, 20 runs each, model already loaded | Median and slowest time from end of clip to text |
| **Several rooms** | 1, 2 and 4 clips at the same moment | Time until the last one finishes |
| **Accuracy** | About 40 sentences read aloud, near and across the room | Word error rate |
| **Names** | Sentences with Beaky, Mango, Kenny, Caroll and Hopper, with and without a hint listing the names | How often each name is right |
| **Silence** | 10 minutes of an empty room, with and without speech detection | Words invented from nothing |
| **Heat** | 30 minutes of steady work | Temperature, power, slowdown |

Notes:

- Whisper always processes a 30-second window, so a 2-second clip costs nearly as much as a longer one.
  Many short remarks are the hard case.
- **Silence matters most for always-hot mics.** Whisper can invent sentences from noise, and a bird
  would answer them. Speech detection in front of Whisper is expected to be required.
- The sentences are in [stt-test-sentences.md](stt-test-sentences.md). They are made up, not copied from
  real conversations.
- The list says the five names 33 times, so passing means at most one miss in the recording near the mic.
- Keep recordings and transcripts out of this repository. It is public.

### Results: speed on the GTX 1070, 2026-12-30

Same sample clip as the CPU baseline. Median times, model already loaded.

**CUDA 12.4:**

| Model | 2 s clip | 5 s clip | 10 s clip | 2 rooms at once | 4 rooms at once |
|---|---|---|---|---|---|
| base.en | 0.06 s | 0.07 s | 0.11 s | 0.13 s | 0.26 s |
| small.en | 0.16 s | 0.17 s | 0.25 s | 0.35 s | 0.70 s |
| large-v3-turbo-q5_0 | 0.48 s | 0.49 s | 0.53 s | 0.99 s | 1.98 s |
| large-v3-turbo | 0.63 s | 0.65 s | 0.70 s | 1.29 s | 2.60 s |

**Vulkan:**

| Model | 2 s clip | 5 s clip | 10 s clip | 2 rooms at once | 4 rooms at once |
|---|---|---|---|---|---|
| base.en | 0.14 s | 0.16 s | 0.20 s | 0.31 s | 0.65 s |
| small.en | 0.41 s | 0.43 s | 0.53 s | 0.90 s | 1.74 s |
| large-v3-turbo-q5_0 | 1.09 s | 1.11 s | 1.17 s | 2.22 s | 4.47 s |

- **CUDA is about 2.5 times faster than Vulkan. Use CUDA.**
- small.en meets both speed targets with room to spare. The turbo models are close to the one-speaker
  target but miss the four-room one.
- Flash attention made no real difference to small.en with either.
- Highest reading: 139 W and 67 °C, with 2 GB of GPU memory in use for the full turbo model. The
  30-minute heat test has not been run.

## What counts as good enough

Starting guesses, to adjust after the baseline:

- **One speaker:** text within 0.5 seconds of the end of a clip.
- **Four rooms at once:** the last text within 1.5 seconds.
- **Accuracy:** at most 5% word errors near the mic. Across the room is recorded, not judged, until the
  real microphones are chosen.
- **Names:** right at least 95% of the time.
- **Silence:** no invented sentences with speech detection on.

These times exclude the pause needed to decide someone has finished talking, which adds to every reply.

## Decision

- **Passes:** use the card to build the rest, then choose the audio host and its GPU for the ten-year
  platform.
- **Fails only with several rooms:** try a smaller model before buying anything.
- **Fails with one speaker:** size a new GPU from the measurements.
