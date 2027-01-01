# Dolby Vision, TrueHD and Atmos validation

This checklist is for the MPVKit-S based playback path in Skyler. Do not mark a case as passed from a successful compile alone; each playback case requires an actual device and, for Atmos, a compatible external audio route.

## Intended playback path

- MPV 0.43 libmpv render API, explicitly requesting `gpu-next` through the OpenGL render context, with legacy `gpu` fallback if gpu-next cannot initialize.
- libplacebo 7.387.0 built with Dolby Vision support (`dovi=enabled`) and libdovi 3.3.2.
- FFmpeg n9.1 with the HEVC decoder, `dovi_split` bitstream filter, and TrueHD/E-AC-3 decoders.
- MPV's Dolby Vision enhancement-layer pairing path for Profile 7 MEL/FEL.
- iOS audio prefers MPV's AVFoundation output, backed by `AVSampleBufferAudioRenderer`; AudioUnit remains the fallback.

## Video cases

| Case | Expected check |
|---|---|
| Dolby Vision Profile 5 | Dynamic RPU metadata is processed by gpu-next; no forced SDR filter. |
| Dolby Vision Profile 8.1 | RPU metadata is processed; HDR10-compatible fallback remains correct when required. |
| Dolby Vision Profile 7 MEL | Base/enhancement layer pairing is active and output remains stable. |
| Dolby Vision Profile 7 FEL | Enhancement layer is decoded and combined; verify visible detail/gradation against a known reference. |
| HDR10 / HLG | Existing HDR playback remains correct and is not mislabelled as Dolby Vision. |
| SDR | No unintended HDR tone mapping or colour shift. |

Record the source profile, selected renderer, hardware decoder, output transfer function, and whether dynamic metadata was actually observed. A track's Dolby Vision profile field alone does not prove that RPU processing occurred.

## Audio cases

| Source | Expected check |
|---|---|
| E-AC-3 JOC / Dolby Atmos | On a compatible AirPlay receiver, verify Apple's rendering mode reports Dolby Atmos and the receiver confirms Atmos. |
| E-AC-3 without JOC | Plays normally as E-AC-3; do not label it Atmos. |
| TrueHD 5.1 | Decodes losslessly to multichannel PCM with correct channel mapping. |
| TrueHD 7.1 | Decodes losslessly to 7.1 PCM when the output route supports it. |
| TrueHD Atmos | On iOS this path decodes to PCM; it does not claim TrueHD object-metadata bitstream passthrough. |
| AAC / AC-3 / DTS | Existing audio output and fallback remain functional. |

For Atmos, capture the app's `AVAudioSession.renderingMode` diagnostic and the external receiver's format display. A codec-profile string by itself is not proof of Atmos output.

## Subtitles and Picture in Picture

- SRT, WebVTT, ASS/SSA and image-based subtitle tracks render correctly.
- Subtitle selection, styling, delay, and external subtitle loading continue to work.
- Enter and exit Picture in Picture during playback; verify video and audio remain synchronized.
- Seek, pause/resume, switch audio/subtitle tracks, and rotate or resize while in PiP.
- Background/foreground transitions do not leave a frozen frame or stale audio session.

## Performance and regression checks

- 4K HEVC HDR at 23.976 fps and 59.94 fps.
- Long playback session for memory growth, thermal throttling, and audio drift.
- Seek repeatedly across scene cuts and chapter boundaries.
- Confirm the player remains MPV; no automatic AVPlayer switch.
- Confirm a gpu-next initialization failure falls back to legacy gpu without losing playback.

## Evidence to record

- Skyler commit and MPVKit-S release tag.
- Device model and iOS version.
- Dolby Vision profile and source codec.
- Log line showing `renderer=gpu-next` or the explicit legacy fallback.
- `hwdec-current`, audio codec/profile, and Apple's rendering mode.
- Receiver model and its displayed audio format for Atmos cases.
- Short notes for any subtitle or PiP regression.

**Status:** implementation/build work is in progress; none of the physical-device cases above should be considered passed until they have been run and recorded.
