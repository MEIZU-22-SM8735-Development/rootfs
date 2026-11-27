# M2582 DisplayPort audio

Tested on builds `1115-2215` and cleanup `1115-2249`: 48 kHz, S16_LE, stereo over DP0. Internal
speakers and their amplifiers are not part of this configuration.

## Files installed on the phone

| Source | Destination |
|---|---|
| `MEIZU-22-DP-tplg.bin` (generated, not stored here) | `/usr/lib/firmware/qcom/tuna/MEIZU-22-DP-tplg.bin` |
| `MEIZU-22-DP.conf` | `/usr/share/alsa/ucm2/conf.d/tuna/MEIZU-22-DP.conf` |
| `MEIZU-22-DP-HiFi.conf` | `/usr/share/alsa/ucm2/Qualcomm/tuna/MEIZU-22-DP-HiFi.conf` |
| `51-meizu22-dp.conf` | `/etc/wireplumber/wireplumber.conf.d/51-meizu22-dp.conf` |

The kernel requires the GPR/APM/DAI nodes in `meizu-m2582-audio.dtsi`, the
`tuna` sound-card match, ALSA/QDSP6 configuration, and the GPR probe callback
ordering fix. `build-kernel.sh` in the tools repository keeps the validated audio
options. The DSP graph is deliberately limited to one frontend and DP0.

## Building the topology

`MEIZU-22-DP-tplg.bin` is a build product, so it is not committed here: it is
generated from `MEIZU-22-DP.m4` by the topology compiler. The shared macros are
from https://github.com/linux-msm/audioreach-topology, revision
`d6bb205aca5f4b8fa6b2f44cf8b5f6a081cbf037`; keep that license with the tree you
compile in.

```sh
# from the workspace root, with the tools repository checked out next to this one
python3 ../tools/build_dp_audio_topology.py
```

The external backend stream `DISPLAY_PORT_RX_0 Playback` is created by the
kernel DAI and is intentionally not defined as another frontend in the topology.
An ALSA topology compiler may warn about that external stream.

## Verification and limits

`aplay -l` lists `MEIZU-22-DP`, PCM 0, and the monitor's ELD lists stereo LPCM.
`alsaucm -c hw:0 list _verbs` lists HiFi. PipeWire exposes
`alsa_output.platform-sound.HiFi__HDMI__sink`; its UCM path is named HDMI even
though the physical transport is DisplayPort. A test tone played through this
PipeWire sink was confirmed by ear, together with display/touch/audio hotplug.

The initial SPF-state query still times out. A factory-shaped-header experiment
did not resolve it and was reverted during cleanup. Buffer mapping, graph setup,
streaming and audible playback succeed; that separate initialization query
remains to investigate. Higher audio rates, 24-bit and multichannel are not
validated.
