<p align="center"><img src="assets/lamp.png" width="128" height="128" alt="LAMP's two-tone lamp icon"></p>

# LAMP — Lev's Assembly Media Player

A small media player for Windows and Linux x86-64 and Apple Silicon macOS with handwritten assembly decoders and a native assembly UI. Audio comes first. The long-term goal is to support the relevant formats and playback features people use in **mpv**, with a small runtime and low CPU use.

**Current source: 0.4.0-dev, an early media prototype.** WAV, AIFF/AIFC, native FLAC, MP3, MP2/MP1, Ogg/Vorbis, Ogg/Opus, Ogg/Speex and FLAC in Ogg play in source builds, including chained and multiplexed Ogg files, WavPack (`.wv`, lossless and hybrid), Monkey's Audio (`.ape`, versions 3930–3990), Matroska/WebM files with Opus, Vorbis, FLAC, ALAC, AAC, AC-3/E-AC-3, WavPack, MPEG audio or PCM tracks (plus Speex in Matroska), MP4/M4A/MOV files with AAC-LC or HE-AAC, AC-3/E-AC-3, ALAC, MPEG audio, Opus, FLAC, PCM, G.711, IMA4 or GSM tracks (including the audio of video files and fragmented MP4), raw ADTS and LOAS/LATM AAC and raw AC-3/E-AC-3, and the audio of MPEG transport and program streams (`.ts`, `.m2ts`, `.mpg`, `.vob`) with MPEG audio, AAC (ADTS or LATM), AC-3 or DVD and Blu-ray LPCM (with partial E-AC-3 in transport streams). Opus supports family 0 mono/stereo and family 1 layouts with 1–8 speaker channels, downmixed to stereo. Its elementary decoders include RFC 8251 updates and pass all 120 official vector checks across five output rates and mono/stereo. Windows builds also offer experimental H.264 Baseline/Main/High 8-bit I/P/B video-only playback, file checking and NV12 export, including retained short/long-term references and display-order output; higher bit depths, A/V synchronization, subtitles and network streaming remain future work. The published v0.3.0 prerelease contains WAV, native FLAC, MP3 and Ogg/Vorbis.

[Website](https://levkropp.github.io/lamp/) · [Download v0.3.0](https://github.com/levkropp/lamp/releases/tag/v0.3.0) · [Roadmap](ROADMAP.md) · [Compatibility matrix](docs/compatibility.md) · [Technical details and limits](docs/technical.md) · [Apple Silicon build](docs/macos.md)

![LAMP's assembly playback controls](site/assets/player.png)

## Why LAMP?

- Handwritten x86-64 assembly runtime and decoders, SSE2 baseline. One GNU-syntax source tree builds a static, libc-free Linux executable with `as`/`ld` and Windows executables with LLVM, following [Rhun](https://rhun.app/)'s approach.
- Event-driven playback, a decode worker, and buffered PCM to absorb short scheduling stalls: WASAPI on Windows, the PulseAudio native protocol on Linux (PulseAudio or PipeWire), without libpulse. macOS uses native ARM64 Core Audio and AppKit adapters with translated shared decoders.
- A compact mpv-inspired UI, with Rhun's assembly UI approach and minimalist visual style as references.
- No codec DLL, C runtime, FFmpeg subprocess, or mpv engine in the player. Normal Windows system DLLs provide platform services; on Linux the player makes raw system calls. macOS uses libSystem, AppKit and AudioToolbox, and VideoToolbox/AVFoundation for the video commands.
- MIT project license, with preserved MIT/MIT-0/CC0/BSD notices for reference-derived algorithms and data.

LAMP aims to reduce stutters. It cannot guarantee uninterrupted playback during arbitrary system or driver stalls. [Same-machine playback measurements](docs/playback-benchmark.md) compare its assembly engine with mpv and VLC: headless on Windows, and on Linux through one PulseAudio server with startup, seek, CPU, memory and wakeups, idle and under load. On Linux, LAMP starts in 5–25 ms against 79–108 ms, and wakes about 21 times a second playing against 58–410. It uses 3–7 MiB resident against 50–62 MiB, and does not wake at all while paused. Shipping-GUI and audible-latency measurements remain pending.

## Run

Windows 10/11 x64 with a working default audio output is the primary desktop target. Build from source for Opus, Speex and AIFF/AIFC support, or download the earlier [v0.3.0 Windows prerelease](https://github.com/levkropp/lamp/releases/tag/v0.3.0). Open `bin\lamp.exe` and drop audio files or folders onto the window; they play as a gapless list.

In the Windows player, F/F11 toggles fullscreen, C toggles compact mode and Esc restores the preceding mode. Tab/Shift+Tab moves through the named buttons and sliders; Enter/Space activates buttons, and arrows or Home/End adjust a focused slider. L opens the queue: browse filenames with the arrow keys or type a prefix, then press Enter to play an entry. See the [control table](docs/technical.md#run) for all shortcuts and the remaining native Windows accessibility checks.

```powershell
.\bin\lamp.exe 'C:\Music\track.ogg'
.\bin\lamp-cli.exe 'C:\Music\track.flac'
.\bin\lamp-cli.exe --check 'C:\Music\track.mp3'
.\bin\lamp-cli.exe --decode 'C:\Music\track.ogg' '.\track.f32'
.\bin\lamp-cli.exe --exclusive --rate device 'C:\Music\track.flac'
```

Current Windows source builds offer [exclusive stereo WASAPI output](docs/exclusive-output.md) with `--exclusive`, or **Output mode** in the window's context menu. It reserves the endpoint and requires a supported session rate; shared playback is the default. The window's **Output sample rate** menu chooses the first opened file's rate, the device mix rate or a fixed rate. Changes keep the heard file, position and pause state. [Native checks](docs/devices.md#windows-output-mode-and-rate-controls) cover the menus and hidden-window transitions; CLI checks cover six audio families, exact final tails and busy-device rejection.

Apple Silicon Macs need macOS 12 or later. Build with Python 3 and Xcode command line tools, then open the native app bundle:

```sh
./build.sh
open build/macos/LAMP.app
build/macos/lamp-cli 'Music/track.flac'
build/macos/lamp-cli --check 'Music/track.opus'
build/macos/lamp-cli --decode 'Music/track.ogg' 'track.f32'
```

The Mac app has Open, Finder file-open/drop handlers, lists that mix audio and video, next/previous, resume for video, pause/replay, stop, timeline seeking and volume controls. Cmd+O opens; Cmd+Q quits. The CLI supports multi-file queues, `--repeat`, `--start`, `--resume`, `--rate HZ`, `--track`, `--tags`, `--chapters` and `--cover`. The CLI also supports next/previous, arrow and chapter keys, and repeat toggling. `--video-play` plays H.264, HEVC, VP9 and AV1 files (MP4/MOV, Matroska, WebM) with their audio ([Mac video](docs/macos-video.md)). Device controls and additional AppKit controls remain in progress. The current shared decoders build natively on ARM64, and the local bundle is ad-hoc signed. See [Mac build strategy, controls, verification and limits](docs/macos.md). The published v0.3.0 download remains Windows-only.

On Linux x86-64, `./build.sh` produces a static `build/lamp-cli` with the same decoders, playback, checks and export. It plays through PulseAudio or PipeWire's pulse server by speaking their native protocol directly:

```sh
./build/lamp-cli ~/Music/track.flac
./build/lamp-cli --check ~/Music/track.mp3
./build/lamp-cli --decode ~/Music/track.ogg track.f32
./build/lamp-cli --tags ~/Music/track.m4a
./build/lamp-cli --chapters ~/Music/book.m4b
./build/lamp-cli --cover ~/Music/track.mp3 cover.jpg
./build/lamp-cli ~/Music/album/*.flac
./build/lamp-cli --start 1:30 --repeat ~/Music/album/*.flac
./build/lamp-cli --list-devices
./build/lamp-cli --device Headphones ~/Music/track.flac
```

The Linux desktop window is not available yet; see the [roadmap](ROADMAP.md).

Several files play, check or export as one gapless stream at the first file's rate (later files at other rates are resampled; files that cannot play are skipped), and M3U/M3U8/PLS playlists add their entries. During playback N/P move to the next/previous file, [/] move to the previous/next chapter, the arrow keys seek and R toggles repeat, in the console and in the Windows player, which also takes dropped or opened folders and shows the file being heard; `--start TIME` begins the first file later (exactly, for `--check` and `--decode`), `--repeat` loops the list, `--resume` starts where Q stopped the same list and `--track N` plays each file's Nth audio track. The Windows player's Remember playback position setting resumes expanded lists across launches, including paused stops; its Audio track submenu chooses tracks per queue entry while retaining pause and position ([track notes](docs/tracks.md)); see [queue notes](docs/queue.md). `--list-devices` lists the outputs and `--device` plays on one of them (the Windows player's context menu chooses one too); a lost output reopens where it was heard; `--rate HZ` or `--rate device` resamples every file with LAMP's own filter, to HZ or to the output's rate; see [device notes](docs/devices.md). `--tags` prints the file's title, artist, album, album artist, date, track, disc, genre, comment and composer as `key=value` lines (ID3v2/ID3v1/APEv2, Vorbis comments, MP4, Matroska, RIFF INFO, AIFF, CAF and ASF tags; see [tag notes](docs/tags.md)); playback prints them first, and the Windows player shows the artist and title. `--chapters` lists the file's chapters as `HH:MM:SS.mmm title` lines (Vorbis comments, FLAC cue sheets, ID3v2 `CHAP` frames, Matroska and MP4 chapters; see [chapter notes](docs/chapters.md)). `--cover` writes the embedded cover art (ID3v2, FLAC, Vorbis comment, MP4, Matroska, APEv2 and ASF pictures) to a new file, and the Windows player shows it above the title; see [cover notes](docs/cover.md). `--check` decodes without an audio device. `--decode` writes little-endian float32 PCM with two interleaved channels; mono is duplicated. Opus output is 48 kHz; AIFF/AIFC rates round to integer hertz; chained Ogg files use their first link's rate; other formats use their source rate. The destination must be new. Failed exports can leave partial output.

When many short files decode ahead, navigation still follows the file being heard. The Windows player can fall back to its filename while detailed metadata is unavailable; chapter keys restore its chapter data on the playback worker and preserve pause. See [queue retention and verification](docs/queue.md#verification).

| Format | Current support |
| --- | --- |
| HEVC (Mac app and CLI) | Experimental, as H.264 below: MP4/MOV and Matroska, 8 and 10 bits 4:2:0, rotation, NV12/P010 export, decoded by VideoToolbox; [packet checks](docs/hevc.md), [commands and limits](docs/macos-video.md) |
| VP9, AV1 (Mac app and CLI) | Experimental, as H.264 below: WebM, Matroska and MP4, 8 and 10 bits 4:2:0, NV12/P010 export, decoded by VideoToolbox (AV1 on Macs with a hardware decoder); [packet checks](docs/vp9-av1.md), [commands and limits](docs/macos-video.md) |
| H.264 (Mac app and CLI) | Experimental MP4/MOV and Matroska playback synchronized to the heard audio, with exact seeking, pause and stepping; Annex B video; the same 8-bit Baseline/Main/High subset, checking and NV12 export, decoded by VideoToolbox; [commands and limits](docs/macos-video.md) |
| H.264 (Windows CLI) | Experimental Annex B and MP4/MOV Baseline/Main/High 8-bit I/P/B video-only playback, CABAC/CAVLC, P/B weights, 8×8/custom quantization, retained references, pause/step and display-order NV12 export; MP4 uses file timestamps and supported edits; higher bit depths and A/V sync remain unfinished; [commands and limits](docs/h264.md) |
| AIFF / AIFC | Signed PCM 1–32-bit, AIFC byte-order/fixed-container variants, float32/64, G.711, IMA4 and GSM 06.10; 1–8 channels, ordered Core Audio layouts, rounded 8–192 kHz output |
| WAV | Little-endian RIFF/RF64/BW64, Sony Wave64 and big-endian RIFX audio framing, PCM 8/16/24/32-bit or float32/64; 1–8 channels, extensible valid bits/layouts, 8–192 kHz; G.711 A-law/µ-law, 2–5-bit IMA and Microsoft ADPCM, G.726, G.722 and GSM 06.10, MPEG audio and AC-3 data; [details](docs/wav.md#compressed-audio) |
| GSM 06.10 | Full-rate speech in WAVE (Microsoft's blocks), AIFF-C, QuickTime MOV and raw `.gsm`, bit-exact with libgsm; exact seeks; [details](docs/wav.md#gsm-0610) |
| Native FLAC | 1–8 channels, 4–32-bit, 8–192 kHz; CRC checks; speaker-mask-aware stereo downmix |
| MP3 | MPEG-1/2/2.5 Layer III, mono/stereo, CBR/VBR, encoder trimming when tagged |
| MP2 / MP1 | MPEG-1 and MPEG-2 (16–24 kHz) Layers II and I: all allocation tables, stereo/joint/dual/mono, CRC checks; exact seeks |
| Ogg/Vorbis | 1–255 channels, floor 1, mapping 0; stereo output, CRC and granule checks |
| Ogg/Opus | Development source: family 0 mono/stereo or family 1 with 1–8 speaker channels downmixed to stereo; 48 kHz output, header gain/pre-skip/end trimming |
| Ogg/Speex | Development source: all NB/WB/UWB submodes, mono/intensity stereo, grouped packets, VBR/VAD/DTX, tags, delay/granule trimming and exact seeks; [limits and verification](docs/speex.md) |
| FLAC in Ogg | FLAC-in-Ogg 1.0 mapping with the native FLAC limits; exact seeks |
| Matroska / WebM | Audio track with Opus, Vorbis, FLAC, ALAC, AAC (LC, HE-AAC), AC-3/E-AC-3, WavPack, MPEG Layers I–III or PCM; Matroska also supports Speex through ACM; lacing, unknown sizes, CodecDelay, SeekPreRoll and signed per-block DiscardPadding; timestamp gaps, overlap/negative clipping and media-time seeks ([clock details](docs/matroska-clock.md)); video and other tracks skipped; [details](docs/matroska.md) |
| MP4 / M4A / MOV | Audio track with AAC (LC, HE-AAC), AC-3/E-AC-3, Apple Lossless (16–32-bit, 1–8 channels), MPEG Layers I–III, Opus, FLAC, QuickTime/ISO PCM, G.711, IMA4 or GSM; progressive or fragmented; edit lists and sample durations trim the start and end; [details](docs/mp4.md) |
| MPEG-TS / PS | First supported audio stream of transport streams (188/192/204-byte packets, PAT/PMT, DVB AC-3 descriptors) and MPEG-1/MPEG-2 program streams (VOB AC-3 substreams): MPEG audio, ADTS or LATM AAC or AC-3, decoded and seeked as the raw stream; partial E-AC-3 in transport streams; DVD LPCM (16/20/24-bit, 1–8 channels) and Blu-ray LPCM (16/24-bit, mono to 7.1); [details](docs/mpegts.md) |
| AAC | AAC-LC (object type 2), 8–96 kHz, indexed and bounded PCE layouts through eight channels, M/S, intensity, PNS, TNS and pulses; HE-AAC spectral band replication (explicit, backward-compatible or implicit signalling, 16–96 kHz output) and HE-AAC v2 parametric stereo; in MP4, Matroska, ADTS `.aac` or [LOAS/LATM](docs/latm.md) (`.loas`, `.latm`, DVB transport streams); [details](docs/aac.md) |
| AC-3 | Dolby Digital (ATSC A/52, bsid 0–10 including half and quarter rates), 32–48 kHz, every channel mode with LFE, block switching, coupling, rematrixing, delta bit allocation, dynamic range; CRC checks with FFmpeg-style concealment; in raw `.ac3`, Matroska or MP4; [details](docs/ac3.md) |
| E-AC-3 (partial) | Conventional mantissas, six-block AHT and spectral extension in independent/converted substream 0, 32/44.1/48 kHz, mono to 5.1 and dual mono, variable block counts; raw `.ec3`/`.eac3`, Matroska, progressive/fragmented MP4 and MPEG-TS; experimental enhanced coupling with literal ATSC normalization, independent interoperability validation and dependent channels pending; [profile and timing limits](docs/eac3.md) |
| ASF | Local unencrypted audio: PCM/float, G.711, IMA/Microsoft/Duck ADPCM, MPEG audio, AC-3 or AAC; selected-stream tags, covers, chapters, audio spreading and embedded stream properties; all supported audio paths apply [object clocks, preroll and stream offset](docs/asf-gathered.md) for gaps, clipping and media-time seeks; WMA remains open; [details](docs/asf.md) |
| AVI | First supported audio stream of AVI and OpenDML files: PCM, float, G.711, IMA/Microsoft ADPCM, MPEG audio, AC-3 or AAC, in chunks of any size; video and other streams skipped; [details](docs/avi.md) |
| AU | Sun/NeXT `.au`/`.snd`: signed 8–32-bit and float32/64 big-endian PCM, G.711, G.726 or G.722, 1–8 channels, unknown data sizes, annotation tags; exact seeks; [details](docs/au.md) |
| FLV | Flash Video audio: PCM, G.711, Flash ADPCM (2–5-bit codes), MP3, AAC or 16 kHz mono Speex; all supported audio paths use signed tag clocks for gaps, clipping and media-time seeks, including fragmented PCM/G.711/MPEG ([clock and fragment rules](docs/flv-gathered.md)); video, script and other tags skipped; [details](docs/flv.md) |
| CAF | Apple Core Audio Format with linear PCM (8–32-bit, float32/64, either byte order), G.711, IMA4, ALAC, AAC, MPEG audio, AC-3 or Opus; channel layouts, packet tables with priming/remainder trimming; [details](docs/caf.md) |
| WavPack | WavPack 4/5 lossless and hybrid audio, with automatic native `.wvc` companions restoring hybrid audio to lossless; 8–32-bit integer and float, extra bits and shifts, joint and false stereo, 1–8 channels mixed to stereo, 8–192 kHz; block CRC checks; native `.wv` (ID3v2/APE tags skipped) or Matroska; exact seeks; DSD and container correction side data remain open; [details](docs/wavpack.md) |
| Monkey's Audio | `.ape` versions 3930–3990 (Monkey's Audio 3.93 and later): mono and stereo, 8/16/24-bit, 8–192 kHz, compression levels fast to insane, 24-bit files of either predictor arithmetic; frame CRC checks; exact seeks; earlier versions not yet; [details](docs/ape.md) |
| Ogg files | Chained links and multiplexed streams: each link plays its first Vorbis, Opus, Speex or FLAC stream (video and other streams are skipped); links at another rate are resampled to the first link's rate |

See [precise coverage, limitations, and verification](docs/technical.md) before relying on a particular stream variant. Native surround output remains unfinished. [Ogg links, multiplexed streams, FLAC-in-Ogg and the resampler](docs/ogg.md) have their own notes. [WAV](docs/wav.md), [FLAC](docs/flac.md) and [Vorbis](docs/vorbis.md) speaker layouts downmix to stereo; WAV also accepts left-aligned valid bits and float64 samples. WAV and AIFF/AIFC seek directly; native FLAC uses seek tables or searches validated frames; MP3, Vorbis and Opus use sparse indexes.

RF64/BW64 audio framing adds checked 64-bit lengths and direct seeks beyond 4 GiB. Its suite checks 538 files, 16 sparse large-file fixtures, 8,950 exact seeks and 312 malformed-input rejections. BW64 uses the existing WAVE speaker policy; ADM scene/object rendering remains unfinished. See [container rules and comparator limits](docs/wav.md#rf64bw64-framing-and-large-files).

AIFF/AIFC adds signed PCM, float32/64, ordered Core Audio layouts and sample-exact direct seeks. Its suite checks 1,977 files, 19 sparse large-file cases, 30,443 seeks and 303 malformed-input rejections. Output remains stereo; rates round to integer hertz. See [AIFF/AIFC coverage and reference limits](docs/aiff.md).

Vorbis now decodes 1–255 native channels. Standard 1–8-channel layouts use the documented stereo speaker policy; larger application-defined layouts output ports 0/1 while every channel is decoded and validated. Its suite checks 797 files, 23,910 native/stereo seeks, protected output, cancellation, allocation release and 14 malformed/resource-limit rejections. Independent Xiph and specification references check native PCM before mixing. See [Vorbis coverage and comparator limits](docs/vorbis.md).

## Controls

| Control | Action |
| --- | --- |
| O / Ctrl+O; file drop | Open audio |
| Space; playback button | Pause/resume or replay |
| Left / Right | Seek ±5 seconds |
| Home; timeline click | Start; seek to position |
| Context menu → Audio track | Automatic or numbered audio track; retain paused position |
| Up / Down; volume bar | Adjust volume |
| M | Mute/unmute to 100% |
| Q | Close |

On Windows, the controls hide after 2.5 seconds of inactivity during playback and seeking runs on a worker. The Mac interface uses persistent native controls; seeking currently reopens/repositions synchronously. Mac keyboard bindings also include F for fullscreen and Escape to leave fullscreen. WAV and AIFF/AIFC jump directly to the sample; native FLAC uses a validated seek table or a bounded frame search, including files with unknown duration. Exhausting the search budget falls back to sequential decoding. MP3 restores an indexed reservoir and decodes two frames of pre-roll before the target. Vorbis restores an Ogg packet boundary and decodes one packet to rebuild overlap. Opus restores a packet boundary at least 80 ms before the target to rebuild decoder state; near the beginning it applies normal pre-skip. These indexes are built from headers when opening a file. Paused seeking keeps audio stopped until resume. The console accepts Space to pause and Q/Ctrl+C to stop.

## Build and verify

LAMP follows [Rhun](https://rhun.app/)'s build approach: GNU assembler syntax (`.intel_syntax noprefix`) shared by every platform, no external codec library. The code uses the Microsoft x64 calling convention on Windows and Linux; the Mac translation uses native ABI bridges. `src/` holds the shared decoders, `src/win/` the WASAPI engine, GDI UI and Win32 services, and `src/linux/` raw-syscall services and the Linux command line.

**Linux** needs GNU binutils (`as`, `ld`):

```sh
./build.sh                       # build/lamp-cli, static and libc-free
python3 tests/run.py --quick     # smoke, table provenance, 35 Opus oracle suites, Ogg CRC
python3 tests/run.py             # adds every FFmpeg-based PCM, seek, layout and container suite,
                                 # and bit-exact playback through a private PulseAudio null sink
```

The Monkey's Audio suite encodes its fixtures with JMAC (`libjmac-java` and a Java runtime); `tests/run.py` skips it when they are missing.

**Windows** needs [LLVM](https://llvm.org/) (`llvm-mc`, `lld-link`, `llvm-dlltool`, `llvm-rc`; for example `winget install LLVM.LLVM`) and Python. The same script also cross-builds the Windows binaries from Linux or macOS:

```powershell
.\build.ps1                      # or: python tools/build-windows.py
node .\tests\verify-runtime.js
node .\tests\smoke.js
python .\tests\run.py --quick
.\tests\verify-engine.ps1         # WASAPI lifecycle (Windows only)
.\tests\render-ui.ps1
.\package.ps1
```

For Apple Silicon, `./build.sh --release` builds the ARM64 app and CLI. Python is used only during the build. `tools/arm64.py` is the pinned MIT Rhun translator; `tools/arm64_lamp.py` adds the instructions used by LAMP. No translated code is interpreted at runtime.

```sh
python3 tests/verify-macos.py --layouts --opus --audio --ui
python3 tools/package-mac.py
```

Mac verification additionally needs Python 3.12+, Node.js and FFmpeg with libmp3lame/libopus. It builds the bundled, hash-verified Xiph/Opus references into test artifacts only. Audio/UI checks need a desktop session and working output device. Generated reports, translation artifacts and binaries live under `build/macos`. The package contains the app, CLI, notices and a SHA-256 manifest. [Mac verification scope](docs/macos.md#verification) is separate from the Windows results below.

The prebuilt ICO and decoder tables are included. A normal build needs no codec library or reference C compiler; import libraries come from `src/win/*.def`. Both Windows players use custom assembly entry points and no default libraries. The development build measures **488,960 bytes for `lamp.exe`** and **459,776 bytes for `lamp-cli.exe`**, including icon resources; release manifests record exact sizes and hashes.

To build while the player is open, use `./build.ps1 -OutputDirectory ./bin/verify-build`. Pass that directory to `node ./tests/verify-runtime.js ./bin/verify-build` and `node ./tests/smoke.js ./bin/verify-build` to check the new binaries, or `./package.ps1 -BinaryDirectory ./bin/verify-build` to package them. Packaging rejects a binary version that differs from `VERSION`. Test runners honour `LAMP_OUT` for a different output directory.

Test oracles compile reference C (the RFC 6716/8251 Opus decoder, stb_vorbis, libvorbis) only into test executables, with GCC or Clang on Linux and Visual C++ on Windows. On Linux, prototypes for assembly functions carry `__attribute__((ms_abi))` through `tests/lamp-test.h`.

The codec suites record 43 WAV/FLAC, 103 MP3, and 83 Vorbis checks, plus 4,425 exact WAV/FLAC/MP3/Vorbis seek checks and 6,768 Opus seeks against an independently positioned RFC 8251 reference decoder. Separate depth/layout suites check 965 WAV files with 14,475 exact seeks and 404 FLAC files with 6,060 exact seeks, guarded reads, cancellation and allocation release. Ogg seeking includes continued packets, cropped starts, granule origins and bounded index compaction. Engine lifecycle, malformed-input, stress and codec reference tests add separate coverage. These checks do not establish complete format conformance. [Test instructions](docs/technical.md#verification) and [recorded reports](reports/README.md) describe what was checked. Full fixture suites need FFmpeg, Node.js and Python; seek and Opus oracle tests additionally use a C compiler for test executables only.

The Ogg CRC pass uses eight-byte table updates while retaining complete validation. On this machine, median reopen time for the recorded ten-minute fixtures fell from 32.7 to 12.5 ms for Vorbis and from 13.8 to 5.3 ms for Opus. These are warm-filesystem decoder timings, excluding WASAPI, the UI and audible latency. [Decoder measurements and scope](docs/technical.md#playback-and-cpu-design) include silence and noise targets. A separate [headless playback comparison](docs/playback-benchmark.md) records mpv 0.41.0 and VLC 3.0.24, startup/seek observations and CPU/RAM during playback, pause and idle across all five formats, with and without four CPU load workers. Its timing clocks differ between players; it does not establish audible latency or a universal performance advantage.

The UI image comes from the actual assembly renderer with synthetic state. `tests/verify-player.py` drives the real window under Wine on a virtual display: lists, keys, buttons, the Output menu and 144 DPI. The open dialog and drag/drop parsing run through the player's own list code with built inputs. Real Explorer drops, the dialog's own window and moving between monitors of different DPI still need desktop verification.

## Roadmap and contribution

Latest Opus work adds family 1 multistream decoding and the RFC stereo downmix. The new integration suite checks 86 generated streams, 1,032 reset-reference seeks, repeated/silent/unmapped channels, gain/trim bounds, malformed packets and cancellation. Another 112 modern-libopus family 1 files pass independent float PCM comparisons, with peak error below 0.000002. The original family 0 suite retains 393 reference streams and 51 modern-libopus fixtures. All 120 official elementary-decoder vector checks pass, including reference PCM/history and final-range validation for 200,750 packets. Playback, pause/resume, stop/reopen and indexed/paused seeking pass for Opus and the existing formats. Native surround routing remains unfinished. See [the decoder-stage notes](docs/opus.md); `python3 tests/verify-opus-components.py` runs 35 suites without FFmpeg or an audio device, and `python3 tests/verify-opus-conformance.py` runs official vectors.

[ROADMAP.md](ROADMAP.md) covers Opus, reliable audio playback, broader codecs and containers, video, subtitles, streaming, and eventual support for everything relevant that mpv supports. The [compatibility matrix](docs/compatibility.md) tracks the current gaps. Goals have acceptance gates, not promised release dates. Hardware decode should be used when it lowers system cost; handwritten assembly alone does not guarantee a faster codec.

The [video scheduling component](docs/video-sync.md) now has a bounded frame queue, audio-clock conversion, pause/step and late-frame rules, verified independently on Windows, Linux and macOS. On the Mac it is [connected to the heard audio position](docs/macos-video.md) for synchronized playback. Windows is not connected yet; its video-only window uses its own clock, with file timestamps for MP4/MOV and nominal timing for Annex B.

The [Windows audio position snapshot](docs/audio-clock.md) now publishes coherent generation/rate/state and consumed media frames for the future A/V connection. It fixes shared-mode position during inserted starvation silence; pause, seek/reopen, stop and exact partial/empty EOF pass muted shared/exclusive native checks. Shared position measures the endpoint queue, not physical speaker latency. Mixed-media playback remains unfinished.

The [native MP4 video packet reader](docs/mp4-video.md) now supplies AVC samples with decode/composition clocks, fragment addressing and supported edit-list clipping to the H.264 packet API. [Windows MP4/MOV commands](docs/mp4-play.md) now play video-only using file timestamps, check files and export NV12; all 1,185 images in the public export matrix match reference bytes. VFR, leading gaps, hidden preroll/postroll, pause, exact timestamp stepping and replay are verified. The real audio clock, synchronized playback, accurate seeking and other container video remain unfinished.

Windows source builds provide [H.264 playback, checking and NV12 export](docs/h264.md) through assembly parsing and Direct3D 11. The [reference-picture extension](docs/h264-references.md) adds up to 16 retained references, non-IDR I pictures, long-term marking and counter wrap: all 626 new hardware images match reference bytes, alongside the existing 115-image IDR regression. The [GPU video-only window](docs/video-present.md) adds SDR crop/aspect/range/matrix handling, pause, frame stepping and replay; 43 rendered images pass color/letterbox checks. The [Main/High extension](docs/h264-profiles.md) adds CABAC, P weights, 8×8 transforms and custom matrices; all 506 new GPU images match reference bytes. Main and High each pass 43 rendered images and reference-dependent playback controls. The [B-picture extension](docs/h264-b.md) adds bidirectional weights and display-order output: all 1,074 new GPU images match 154,151,640 reference bytes. Higher bit depths, other container video and A/V integration remain unfinished.

Keep runtime and codec code in assembly. Use original implementations or carefully attributed permissive references (MIT, MIT-0, BSD-2-Clause, BSD-3-Clause, or CC0). Preserve applicable notices. Test tools may use other languages. Please include the failing media characteristics, a redistributable fixture when possible, and a reference comparison when reporting decoder issues.

## License and references

Original LAMP code and brand assets are [MIT licensed](LICENSE). See [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) for reference-derived code/data and test reference sources. The Mac translator and native helper macros/routines derive from the MIT-licensed Rhun revision recorded in those notices; Rhun branding and assets are not included.

- [Rhun](https://rhun.app/) / [assembly UI reference](https://github.com/vshvedov/rhun)
- [mpv](https://mpv.io/) / [feature reference](https://mpv.io/manual/stable/)
- [Vorbis specification](https://xiph.org/vorbis/doc/Vorbis_I_spec.html)
- [Opus RFC 6716](https://www.rfc-editor.org/rfc/rfc6716.html) / [Ogg Opus RFC 7845](https://www.rfc-editor.org/rfc/rfc7845.html)
