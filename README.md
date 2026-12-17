# Ongaku-Piano

Ongaku-Piano is an 88-key physical-modeling instrument for macOS, iOS, and iPadOS. It runs as a standalone SwiftUI app or as an AUv3 instrument in a compatible host.

## Screenshots

**Player preview on macOS**

<img src="docs/screenshots/piano-player-macos.png" alt="Ongaku-Piano Player on macOS with a white song title and drop shadow over the concert hall photo, a MIDI playlist on the right, and the keyboard at the bottom" width="780">

<img src="docs/screenshots/piano-macos.png" alt="Ongaku-Piano on macOS with the Grain knob, tuning controls, concert voicing comparison, and the full 88-key keyboard" width="780">

| English | 日本語 | 简体中文 |
| :---: | :---: | :---: |
| <img src="docs/screenshots/piano-iphone.png" alt="Ongaku-Piano on iPhone in English" width="200"> | <img src="docs/screenshots/piano-iphone-ja.png" alt="Ongaku-Piano on iPhone in Japanese" width="200"> | <img src="docs/screenshots/piano-iphone-zh-hans.png" alt="Ongaku-Piano on iPhone in Simplified Chinese" width="200"> |

## Build and run

Ongaku-Piano requires macOS 15 or later, or iOS and iPadOS 18 or later. To build, install Xcode and Rust through rustup. The F1 source and calibration data are included in [NativeEngine/F1](NativeEngine/F1).

1. Install the Rust targets for the platforms you plan to build.

   | Build destination | Rust target |
   | --- | --- |
   | Mac, Apple silicon | `aarch64-apple-darwin` |
   | Mac, Intel | `x86_64-apple-darwin` |
   | iPhone or iPad device | `aarch64-apple-ios` |
   | Simulator on Apple silicon | `aarch64-apple-ios-sim` |
   | Simulator on Intel | `x86_64-apple-ios` |

   For example, on an Apple silicon Mac, run the following to add iPhone and iPad build support:

   ```sh
   rustup target add aarch64-apple-ios aarch64-apple-ios-sim
   ```

2. Open `Piano.xcodeproj`. Select **Piano-macOS** for Mac or **Piano** for iPhone and iPad. Xcode builds and statically links the Rust audio engine.
3. To run on a physical iPhone or iPad, select your development team under **Signing & Capabilities** for both the app and its AUv3 extension.

To run the input and event queue regression tests, select **Product → Test** in the **Piano-macOS** scheme. Run the DSP tests with `cargo test --manifest-path NativeEngine/Cargo.toml --workspace --locked --offline`.

## Play

Ongaku-Piano uses [Anime.js 5.0.0](https://github.com/juliangarnier/anime/releases/tag/v5.0.0) for the keyboard, control, and panel animation curves. SwiftUI reads the bundled curves offline and respects Reduce Motion. To regenerate the samples, run `node Vendor/AnimeJS/sample-curves.cjs` from the project root.

- **Keyboard:** Mac displays all 88 keys, from A0 to C8. Click or drag across them to play. On iPhone and iPad, Player and Monitor show all 88 keys. Piano and Effects provide larger multitouch keys, octave arrows and a velocity fader. The keyboard stays at the bottom as you scroll the controls.
- **Pedals:** The Damper, Sostenuto, and Soft switches share a row near the top of the Piano and Effects tabs. The damper fader sets travel from 0% to 100% for half-pedaling. Sostenuto holds the notes that are down when you engage it. Soft engages una corda on the next notes. The **Soft pedal depth** knob sets the sideways hammer travel.
- **Sound controls:** The rotary knobs at the top of the instrument control the sound. Drag a knob vertically to adjust it, or double-click or double-tap it to restore its default. The app saves your settings.
- **Languages:** Use the globe menu to choose English, Japanese, Simplified Chinese, or the system default.

## Concert voicings

The four-way **Concert voicing** switch changes the instrument. On a held chord, the structural response and microphone balance crossfade over 25 ms. Play the chord again to hear the new hammer and string scale. F1 uses the base soundboard. CFX, D-274 and D-282 use individual string scales and structural models. Bridge bending drives the soundboard, and the rim and braces couple that motion to the cast-iron plate. The same switch is available as an indexed AUv3 parameter.

The three concert profiles use relative spectral differences from the joint Nagoya, Tokyo and Berlin recording study. The calibration compares the Bach BWV 826 Sinfonia played by Shion Ota and Mo Zhou at matching stereo microphone positions A and H, with each take normalized to its 420–1,000 Hz energy. Zhou's Brahms Op. 118 No. 1 takes serve as a separate check. The recordings inform the spectral balance. Felt, hammer mass and string losses are effective model values because the performances also vary in touch, pedaling and lid setup. [Comparison recordings](https://www.soundmedia.jp/nuaudktua/) · [Recording setup](https://www.soundmedia.jp/nuaudktua/pressrelease.html)

Use the **A** and **B** buttons beside **Concert voicing** to compare two setups in the standalone app. On first use, both start with your current sound. Each slot remembers its knobs, switches, concert voicing and individual key levels across launches. Edits and WAV export use the selected slot. Switch while listening to a MIDI file or the built-in demo to compare both setups in context.

Use the document menu beside **A/B** to save the selected setup as a named JSON preset or open one on Mac, iPhone, or iPad. Confirm which currently selected slot to replace when loading a preset. The file contains the concert voicing, all sound controls and individual key levels.

| Switch | Listening focus | Instrument reference |
| --- | --- | --- |
| CFX | Defined attack and presence around 1–2.5 kHz | [Yamaha CFX](https://jp.yamaha.com/products/musical_instruments/pianos/grand_pianos/cfx_02/index.html) |
| D-274 | Fuller low-register body and a rounder attack | [Steinway Model D](https://www.steinway.com/pianos/steinway/grand/model-d) |
| D-282 | More energy in the upper partials around 2.5–6.8 kHz | [C. Bechstein Concert D-282](https://bechstein.com/fluegel-klaviere/c-bechstein-d-282/) |

## Sound parameters

The standalone app opens in **Player**. Choose a bundled MIDI piece from the menu immediately to the left of the round play button to start it. Use the round button to play or stop, and drag the fader to seek. Switching tabs preserves playback. The concert hall artwork adapts to portrait and landscape layouts. Mac windows use a 4:3 landscape aspect ratio.

On iPhone and iPad, add MIDI files in Files under **On My iPhone** or **On My iPad** → **Ongaku-Piano** → **MIDI**. The folder button lists these files, including subfolders. Choose **Browse Files** to open MIDI files from another location.

Use **Piano** for instrument settings and individual key levels. **Effects** groups the three EQ bands, filter, reverb and listening position. Wider screens also show the combined EQ curve. **Monitor** displays the model's string drive, bridge motion and soundboard radiation on separate relative scales. Its 28 third-octave bands measure the mixed stereo output from 31 Hz to 16 kHz, with a falling peak indicator in each band.

Use the circular arrow in Piano or Effects to restore the selected A/B slot to its factory sound settings. This resets both tabs, concert voicing, and all 88 key levels. The other slot keeps its settings.

| Control | What it changes |
| --- | --- |
| Hammer | Felt stiffness at the hammer–string contact |
| Strike point | Hammer contact offset from the nominal position, −4% to +4% of the string’s speaking length |
| Brightness | Level of upper frequencies |
| Warmth | Softens the hammer felt on new strikes, reinforces the soundboard's low mids, and gently rounds off the close string pickup. Defaults to 35%. Set to 0% for the original voicing. |
| Attack grain | Adds force-dependent felt texture and per-string variation at the hammer contact, followed by a short body transient. Defaults to 40%. Set to 0% for the previous attack. |
| Decay | Loss in the string loop and how long notes ring |
| Unison | Tuning spread between the two or three strings of a key. At 0% the fundamentals share a tuning target, at 50% they beat slowly, and at 100% the beating is faster. The single-string bass keeps its own tuning. |
| String detune | Adds 0–10 cents to the interval between the outer strings on the next strike. The knob moves in 0.1-cent steps. It keeps the pitch center and the single-string bass tuning fixed. Zero restores the spread set by Unison. |
| A4 reference pitch | 415–465 Hz, default 440 Hz. The app knob moves in 0.5 Hz steps. |
| Stretch tuning | 0–200%, default 100%. Zero flattens the tuning curve. Higher settings tune the bass lower and the treble higher relative to A4. |
| Temperament | Twelve-tone equal temperament, C-based just intonation, or C-based Pythagorean tuning. The selected A4 pitch anchors every scale. |
| Inharmonicity | String stiffness and the spacing of upper partials |
| Resonance | Sympathetic ringing of other strings |
| Soundboard body | Low-mid radiation from the soundboard |
| Room reverb | Reflections and decay from the modeled room |
| Filter cutoff | Stereo Butterworth low-pass on the output, including room reverb |
| Filter slope | 12 or 24 dB/oct (default: 24) |
| Lid reflection | Early reflections and high-frequency screening from the hinged lid |
| Touch curve, Softest strike, Hardest strike | Response between the softest and hardest MIDI velocities. Positive curve values make light playing stronger |
| Lift starts, Fully lifted | Raw pedal travel at first damper lift and at complete release from the strings |
| Hall decay | Low-frequency reverberation time, 0.25–3.25 s |
| Audience mix | Blend between the player and audience positions, including stereo arrivals from the cabinet and the room |
| Stereo width | 0% mono, 100% original stereo, up to 200% wide |
| Low EQ, Mid EQ, High EQ | Three parametric output bands with independent frequency, gain (±6 dB), and Q (0.25–4.00) |
| Volume | Output level |
| Low-volume compensation | Gradually reinforces low-mid soundboard radiation and the sound of pedal-held strings below 50% Volume. Defaults to 65%. Set to 0% to bypass. |

Use **Key levels** to balance individual notes from A0 to C8. Click or drag across the strip to select a key, or use the stepper for single-semitone selection. Adjust its slider from −6 to +6 dB in quarter-decibel steps. The next strike uses the new level. The L/R meters show the digital output after the filter, from −60 to 0 dBFS.

Use the **Filter slope** switch in the sound controls to choose 12 or 24 dB/oct. Filter cutoff sweeps logarithmically from 80 Hz to 18 kHz over 0–95%. The final 5% fades to dry, with exact bypass at 100% (the default).

**Low-volume compensation** uses the instrument's Volume setting as its reference. It reinforces the low mids of the existing soundboard and raises the pickup of already released strings in proportion to damper lift. Sostenuto-held notes receive full pedal weighting, and the boost fades as the dampers settle or a key is struck again. This processing works in the app, AUv3, and WAV export. Its setting is independent of the computer's listening volume. [Equal-loudness contours, ISO 226](https://www.iso.org/standard/83117.html)

**Output EQ** uses three stereo peaking filters. Frequency sets the center, and a higher Q narrows the affected range. Set a band's Gain to 0 dB to bypass it. The EQ applies to live playing, MIDI playback, AUv3, and WAV export. Previously saved EQ gains are retained and now apply to the new bell curves. [Audio EQ Cookbook](https://www.w3.org/TR/audio-eq-cookbook/)

| Band | Center frequency range | Default center | Default gain | Default Q |
| --- | --- | --- | --- | --- |
| Low | 30–480 Hz | 120 Hz | +2.4 dB | 0.76 |
| Mid | 100 Hz–2.5 kHz | 500 Hz | +1.8 dB | 0.76 |
| High | 1.25–16.2 kHz | 4.5 kHz | 0 dB | 1.00 |

The **Tuning** panel takes effect on the next strike. Notes already ringing keep their pitch until struck again. A4 is adjustable in hertz in AUv3, where temperament is an indexed parameter. The standalone app saves the three tuning controls with A/B slots and presets and applies them to WAV export. Set **Stretch tuning** to 0% to hear the pure intervals of the two C-based scales. [Interval ratios and enharmonic spellings](https://math.ucr.edu/home/baez/tuning_book/)

The **Key action noise**, **Key release noise**, **Half-pedal response**, and **Soft pedal depth** knobs are on the main instrument panel and are available for AUv3 automation. The hammer compresses a compliant felt surface over a denser core. Felt noise follows the load on each string, with less treble on soft strokes and less rubbing as the hammer rebounds. Key action blends this contact sound with a later key-bed thump. Playing harder shortens the interval between the two impacts. Key release combines a short key return and a separate damper landing. Undamped treble strings and strings held by the pedal omit the landing component. A higher half-pedal response lifts the dampers earlier in the pedal travel.

**Attack grain** is set for each new strike. Small differences in the felt grooves change when and how strongly the hammer contacts each string. The textured contact force excites the strings and soundboard, then the short residual vibration decays. Strong strokes bring it out and una corda softens it. The same control is available in AUv3 and is saved with the app's sound presets.

**Strike point** in the **Voicing** panel changes where the hammer meets the string and reshapes the attack's harmonics. Positive values move it toward the bridge. The midpoint uses the nominal position for each key. The waveguide adjusts the delay on both sides of the hammer and preserves the fundamental tuning. On the shortest treble strings, the shift toward the agraffe can reach the minimum modeled delay. The setting is applied on the next strike and is available in AUv3, A/B settings, presets, and WAV export.

**Cabinet resonance** sets the overall level of twelve damped stereo modes and short reflections from the case. **Cabinet bass** controls the longer rim and air modes (63–207 Hz), **Cabinet mid** controls the case-panel modes (291–832 Hz), and **Cabinet treble** controls the shorter local modes (1.24–3.46 kHz). Each knob also shapes the corresponding reflection band and is neutral at 50%. Cabinet resonance defaults to 12% for new settings. Set it to 0% to bypass the cabinet. All four controls are on the main instrument panel and in AUv3.

Unison and inharmonicity have three settings (0%, 50%, and 100%). New strikes use the selected string design. Lid opening has closed, half-open, and open positions. Other settings have a continuous range in AUv3 and 1% steps in the app.

## MIDI and AUv3

The standalone app automatically connects to available CoreMIDI sources. It responds to strike velocity, release velocity, continuous damper position (CC64), sostenuto (CC66), and the soft pedal (CC67). Use the piano-keys pedal button or send CC66 while holding a chord. Only its damped strings stay lifted when the keys are released. Later strikes follow the damper pedal as usual. Faster key releases settle the felt sooner and produce a stronger key-return sound. Touch input and MIDI events with no release velocity use a neutral value.

The app and AUv3 accept MIDI 2.0 Channel Voice messages in Universal MIDI Packets. The piano uses the incoming 16-bit strike and release velocities and converts 32-bit damper travel directly to the engine's floating-point input. The pedal switches respond to CC66 and CC67, and identical notes in different UMP groups are tracked independently. MIDI 1.0 controllers, hosts, and Standard MIDI Files are supported. [Apple Core MIDI](https://developer.apple.com/documentation/coremidi/incorporating-midi-2-into-your-apps) · [MIDI Association UMP specification](https://midi.org/universal-midi-packet-ump-and-midi-2-0-protocol-specification)

The playlist starts empty and restores any saved entries when you reopen the app. It sits beside the concert photo on wider screens. On a narrow screen, use the list button on the photo. Double-click or double-tap a title to start it. Use the playlist icons to repeat the whole list, repeat the current track, or shuffle. Shuffle plays each track once per pass and starts a new pass when Repeat All is enabled.

Use the plus button to add a [bundled demo piece](Piano/Demos/MIDI-Sources.md) or import a MIDI file. Use a track's menu to move or remove it. The app saves the playlist and keeps its own copies of imported tracks, so edits and playback work offline after relaunch.

### Convert audio to MIDI

Open **Audio to MIDI** using the waveform button in the standalone player, then choose an audio file up to 15 minutes long. You can play the result, save it as a MIDI file, or add it to the playlist. Transcription estimates notes, timing, and velocity. Recordings of a single instrument give the clearest results, including chords played on one piano.

The analyzer blends predictions across overlapping windows and writes MIDI events at absolute positions in the recording. It checks the waveform around uncertain attacks, refines note starts between analysis frames, and trims weak resonance tails. The original performance timing is preserved without snapping notes to a tempo grid.

Conversion runs on the device using the Basic Pitch ICASSP 2022 Core ML model and a Swift adaptation of its note decoder. Xcode builds the model from `Vendor/BasicPitch`.

Use the folder and transport buttons above the keyboard to open, play, or stop a Standard MIDI File (format 0 or 1). Playback follows tempo changes and uses the current piano settings. The transport shows elapsed time and song length. Drag the slider to seek, then release it to apply the new position. Up to four seconds of preceding audio are rendered silently so held notes, half-pedal tails, sostenuto captures, and room reflections are already sounding when playback resumes. Older sustained notes use an estimated decay. A stopped seek takes effect when you next play. Live keys keep sounding through a seek, and CC66 retains its earlier capture of notes in the file. Notes outside A0–C8 and the General MIDI percussion channel are skipped.

In Piano or Effects, use **Assign MIDI tracks** next to the transport to assign each track to the left hand, right hand, or neither. Clear track names such as **Left Hand**, **R.H.**, **左手**, and **右手** are assigned automatically. Left-hand keys light blue and right-hand keys light rose. Both colors appear when both hands hold the same key. Choose **Left hand** or **Right hand** to hear only the assigned tracks while keeping the file's pedal movements. **Both hands** also plays unassigned tracks. A track that mixes both hands can be assigned as a whole. WAV export renders the full piece.

With a MIDI file or a built-in demo loaded, choose **Export WAV** from the waveform menu beside the pedal controls in Piano or Effects. The app renders the full piece from the beginning as 48 kHz, 24-bit stereo PCM, using a snapshot of the current piano settings and per-key levels. Tempo changes, all three MIDI pedals, and the final decay are included. Use **Cancel WAV export** in the same menu to stop rendering.

The app embeds the **Piano: Physical Modeling F1** AUv3 instrument. On Mac, launch `Ongaku-Piano.app` once, then select the instrument on a software instrument track in an AUv3-compatible DAW. On iPhone and iPad, select it in an AUv3-compatible host. The plug-in supports mono or stereo output at 44.1–96 kHz and exposes the same sound controls to the host.

In a host with AUv3 preset controls, choose **Factory defaults** to reset the instrument and all 88 key levels. The **Yamaha CFX**, **Steinway D-274**, and **C. Bechstein D-282** presets start from the same defaults with the corresponding concert voicing. Hosts that support AUv3 user presets can save the edited sound controls and per-key levels for reuse. [Apple AUv3 presets](https://developer.apple.com/documentation/audiotoolbox/incorporating-audio-effects-and-instruments)

AUv3 automation ramps for volume, tone, reverb mix, stereo width, low-pass cutoff, and parametric EQ follow the duration sent by the host. Intermediate values follow a linear ramp in the units shown by the host and update at intervals of up to 16 samples. A new automation event for the same control takes effect from its scheduled position. Switches and controls used only for future strikes continue to accept immediate changes. [Apple AU parameter events](https://developer.apple.com/documentation/audiotoolbox/auparameterevent)

On Mac you can validate the registered instrument with:

```sh
auval -v aumu PF01 LPno
```

## License

Ongaku-Piano's original code is released under the [MIT License](LICENSE).

Spotify's Basic Pitch model and the source code adapted for the Swift transcription pipeline are licensed under the [Apache License, Version 2.0](Vendor/BasicPitch/BasicPitch-LICENSE.txt). The app bundles the license and [Spotify notice](Vendor/BasicPitch/BasicPitch-NOTICE.txt). [Basic Pitch source revision](https://github.com/spotify/basic-pitch/tree/fa5997af0a8210982619003269994a1be25eddf3)

## Audio engine

Ongaku-Piano includes the Rust DSP and calibration data from Physical Modeling Piano F1 by Yoshiyuki Koyanagi (@moutend), based on upstream commit `15f0f76`. [Upstream source](https://github.com/moutend/physical-modeling-piano-f1/tree/15f0f768c8c737563285d08383b635eb588b7589) · [MIT license](NativeEngine/F1/LICENSE)

The standalone app renders stereo through AVAudioEngine at 44.1–48 kHz, depending on the audio route.

| Notes | Strings struck per key |
| --- | --- |
| A0–G♯1 | One wound string, with two vibration polarizations |
| A1–G♯2 | Two strings |
| A2–C8 | Three strings |

The F1 scale models a steel core with a copper wrap in the bass and bare steel from B♭2 upwards. In each concert scale, speaking length, steel-core diameter and copper mass determine nominal tension at the target fundamental. The resulting impedance affects the hammer and bridge. Bending stiffness and tension shift the dispersion of the string loops, and copper mass affects both longitudinal resonance and the loss of upper partials. The player’s tuning and inharmonicity controls also apply to each scale.

| Concert scale | Copper-wound keys (one / two / three strings) | Data used |
| --- | --- | --- |
| Yamaha CFX | 20 (8 / 5 / 7) | Plain-wire gauges and string counts from the 2012 parts handbook. Speaking lengths and copper wrap dimensions are estimated, with a longer middle and upper register informed by Yamaha’s description of the later bridge. [Parts handbook, sections 8-11 and 8-12](https://www.scribd.com/document/700865474/A-Yamaha-Piano-Spare-Parts-Handbook) · [Yamaha’s 2022 CFX announcement](https://www.yamaha.com/en/news_release/2022/22030201/) |
| Steinway D-274 | 20 (8 / 5 / 7) | The published 2.010 m longest speaking length and selected dimensions from an INRIA Steinway D-based scale. Its effective bass density was converted into copper mass around a steel core. [Steinway specifications](https://steinway.co.uk/piano/model-d/) · [INRIA RT-0425, appendix A](https://www.researchgate.net/publication/265569903_Physical_parameters_for_piano_modeling) · [Model D string counts](https://forum.modartt.com/viewtopic.php?id=1650) |
| C. Bechstein D-282 | 17 (8 / 6 / 3) | The published 2.123 m and 1.9065 m maximum bass and middle lengths anchor the scale. Intermediate lengths and wire dimensions are estimated. [C. Bechstein technical specification](https://bechstein.com/wp-content/uploads/2026/06/2026_CB_Tech_Specs_Concert_D-282_DE.pdf#page=13) |

Each key has a hammer-speed curve calibrated at 15 touch levels at 44.1, 48, 88.2 and 96 kHz. The calibration compares the first 300 ms of each dry note with nearby keys, combining stereo energy and estimated loudness. It reduces abrupt changes along a scale while keeping the hammer speed increasing with touch. To regenerate the table after changing the instrument, run `cargo run --offline --release --manifest-path NativeEngine/Cargo.toml -p piano-engine --example regulate`.

The waveguide fits a cascade of first- and second-order all-pass sections to the stiff-string partial frequencies. The fit prioritizes the lower partials and includes the phase of the loss filter and string-end reflection. Fractional delay sets the fundamental. A separate one-pole loop filter progressively attenuates higher frequencies on each round trip. In the bass, the copper winding adds a nominal frequency-dependent loss scaled by its share of the string mass.

Each string has its own waveguide. Small tuning differences produce beating, and the bridge couples the strings to the soundboard and to one another. Piano adjusts unison spread and bridge coupling to bring out these variations. The soundboard body control reinforces the board's low-mid radiation independently of room reverb.

The acoustic scale gives the soundboard modes around 100–500 Hz more time to ring and a stronger contribution at the microphones. The bridge coupling is recalculated with the new modal damping to bound the load on the strings. The hammer heads carry more mass through the bass and middle, tapering toward the shortest treble strings. Coupling through the bridge models the transition from the opening sound to the aftersound. [Weinreich, coupled piano strings](https://www.speech.kth.se/music/5_lectures/weinreic/motion.html)

The string loops apply separate, register-dependent adjustments to broadband loss and flexural loss. The bass retains the fundamental while its upper partials dissipate, the middle register settles sooner, and the treble varies across the transition to the undamped keys. We compared held notes at three strike strengths with Steinway Model B recordings, with the modeled room reverb set to zero. Decay comparisons start 0.20 seconds after tonal onset and use partials that remain above the recording noise. [University of Iowa Musical Instrument Samples](https://theremin.music.uiowa.edu/mispiano.html)

Small, fixed differences in string height stagger the felt contact within each unison. The three treble strings have individual frequency-dependent losses. A quiet stereo pickup of the difference between the outer strings models rocking of the bridge as the unison decays. The damper loss filter follows the note’s fundamental, so felt contact attenuates upper partials without applying the same cutoff to every key. The bass, midrange and treble use separate radiation positions on a nominal soundboard. Each ear receives its own direct paths and short reflections from the lid or its edges. Opening the lid redirects more upper-frequency energy toward the audience position. The path lengths are synthetic, and the room reverb is calculated separately.

Short case reflections carry soundboard radiation around the rim, tail, and keyboard underside. Each band contributes through four paths to each ear, with different arrival times at the player and audience positions. Paths from the underside have opposite polarity. The short response is synthesized from nominal geometry and remains available with room reverb at zero. [Bork, grand piano sound radiation measurements](https://www.ioa.org.uk/system/files/proceedings/ingolf_bork_grand_piano_and_upright_piano_differences_in_sound_and_radiation.pdf#page=2)

The modeled room uses the same listening positions as the cabinet and lid. First- and second-order reflections from the walls, floor, and ceiling use fractional-sample delays and surface-dependent gains. **Audience mix** crossfades the stereo early reflections and adjusts the level of the late reverberation. [Allen and Berkley, image-source method](https://doi.org/10.1121/1.382599)

The late reverb passes through three short allpass filters per ear with different delays on the left and right. A broad lift around 2.1 kHz brings out upper partials as notes fade. Both changes follow **Room reverb** and leave the direct sound, early reflections and hall decay times intact.

In **Effects → Reverb space**, choose Studio, Vienna Musikverein, Amsterdam Concertgebouw, or Boston Symphony Hall. The halls use published dimensions and decay times to set the early reflection paths, frequency-dependent decay, and diffuse stereo tail. They are geometric approximations with modeled surfaces and diffusion. The same spaces are available through the AUv3 **Reverb space** parameter. The default **Hall decay** position gives approximately 1.00, 2.05, 2.00, and 1.85 seconds, respectively. In hosts that show the raw **Hall decay** parameter, 1.00 indicates the selected space's nominal decay. [Published hall acoustics](https://www.phys.unsw.edu.au/music/people/publications/A%20Simple%20Acoustic%20Immersion%20Index.pdf#page=5) · [Musikverein dimensions](https://musikverein.at/wp-content/uploads/2025/10/MV_Raumvergleich_EN.pdf#page=1)

The high register is voiced for a stronger tonal core, with longer string aftersound and quieter action noise. During the opening transient, softer strikes reduce the upper partials of the direct string radiation more strongly, allowing the existing soundboard response to contribute more to the attack. Upper partials decay faster in the treble string loops, while the fundamental has a stronger share of the direct radiation and a longer tail. The highest keys also use shorter, darker mechanical transients. Felt contact damps the upper partials of a string more strongly as its damper closes. The top 19 notes (F♯6–C8) have no dampers and decay naturally after release. These strings can also resonate sympathetically while playing other notes.

The **strike envelope** starts at hammer contact. Across the middle and upper registers, the close pickup adds a band-limited bridge signal that fades at a rate set by register and touch. Light strokes in the middle register favour the fundamental. As the hammer compresses the felt, more upper partials come through. A soft repeat on a ringing note adds less emphasis because the engine compares hammer impact energy with the energy already in the strings. Around G5–C6, both channels also receive a phase-shifted component of bridge rocking to keep the tone audible through unison beats.

String loss rises smoothly during the transition to the quieter aftersound, then returns to the rate set by the instrument and the Decay control. This transition lasts longer in the bass and middle registers than in the treble. The damper continues to respond independently to key release and pedal travel.

The envelope was compared with [University of Iowa Steinway Model B recordings](https://theremin.music.uiowa.edu/mispiano.html) with modeled room reverb off. The comparison used C and G from C2 through C7 at three dynamics, with a separate check on E and B from E2 through E7 at mezzo-forte. Levels were measured relative to each note’s own 180–300 ms window after onset. These recordings guide the shared model across the concert voicings.

As each damper seats, the remaining bridge vibration excites short resonances tuned to that key. The sixth partial contributes in the wound bass, the second partial stands out in the middle, and the fundamental dominates higher up. The **Resonance** control sets the coupling. A raised damper keeps the release path silent. Re-striking the key lets any existing tail fade without feeding the new attack into it.

For comparison, we measured 11 notes from C2 to C7 at MIDI velocities 32, 64, 95 and 119 against the Yamaha C5 recordings in [OpenPiano](https://github.com/qiao/openpiano). The reference was [Accurate-Salamander Grand Piano V6.3](https://www.ir.isas.jaxa.jp/~cyamauch/AccurateSalamander/), adapted by Chisato Yamauchi from Alexander Holm’s [Salamander Grand Piano V3](https://archive.org/details/SalamanderGrandPianoV3), with tuning by Hiroharu Narikawa and a [FLAC edition by Jeff Learman](https://github.com/jlearman/zynthian-salamander-grand). The recordings are [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). They were used only for measurement. The app and AUv3 synthesize the sound at runtime.

The acoustic profile varies hammer stiffness, strike position, and loss slightly from key to key. Felt loading and unloading use different viscosity. After a strong strike, a brief rise in pitch relaxes over 110 ms. The model tracks the smoothed energy of the string waves relative to their peak for that stroke, so early damping also reduces the pitch rise. The tuning filters on a key share a common modulation limit.

Agraffes and the treble capo bar use different string-end reflections. Each key has a front and rear duplex resonance based on its scale, with the damped low segments suppressed. The rear segment also returns a small force through the bridge. The transition, segment lengths and losses describe a nominal concert grand scale. **Pedal noise** controls the damper and soft-pedal mechanism sounds.

The damper model uses wedge felt in the bass and tenor, hybrid felt through the transition, and flat felt on the higher damped keys. Seated felt loss varies by register, letting the lowest wound strings settle more gradually. Partway through the pedal travel, the felt takes more energy from the largest excursions. Contact drops away naturally as individual strings fall below their clearances, leaving a quieter tail. [Part-pedaling measurements by Lehtonen et al.](https://pubmed.ncbi.nlm.nih.gov/19640015/)

Release calibration compares the post-contact level relative to the held note, with modeled room reverb and release noises disabled. The references are mezzo-forte Steinway Model C examples with the pedal up, partly depressed, and fully depressed, plus separate pedal-up examples through C6. Contact timing is estimated from the recorded audio. Partial pedal travel on a MIDI controller is relative to its calibration, while the study used a mechanical damper-height adjustment. [Part-pedaling recordings](https://research.spa.aalto.fi/publications/papers/jasael-part-pedaling/) · [Upper-register recordings](https://research.spa.aalto.fi/publications/papers/jasa-piano-pedal/)

When the damper or sostenuto pedal returns, each freed damper settles at a rate set by its felt shape. Friction is generated while the felt moves into contact with a vibrating string and is panned across the soundboard by register. It works with switch pedals and continuous pedal travel. Held keys, dampers still held by sostenuto, and the undamped treble contribute no landing friction. **Key release noise** controls this string-contact sound as well as the key-return sound.

The felt's closing speed and compression drive a short impact into the soundboard. The key reaches its upper cushion separately, with a modeled delay of about 10–23 ms depending on release velocity. A repeated stroke can catch the key before it reaches the cushion.

After let-off, the hammer crosses a short gap under gravity. A damped shank bending mode responds to the launch and the felt contact force. The backcheck catches the rebounding hammer while the key is held. During key return, the repetition lever briefly supports the head closer to the strings, changing the next stroke. MIDI note timing and release velocity estimate the key's return travel.

On a repeated note, the model recovers each ringing string's displacement at the strike point from the waves and filter states between the hammer and the front termination. It follows the strings as the jack lifts the hammer. With the pedal down, even strokes of equal velocity can meet different strings first and produce different attacks. Changing to an incompatible string design or moving the strike point can reset the stored waves.

For rapid repeats, the hammer loses some speed, with a larger change for gentle strokes and a return to full travel as the interval widens. The damper retains light pressure around half lift. At deeper pedal settings, the felt's grazing contact fades toward the fully lifted response. These adjustments were compared with paired audio and MIDI from a Yamaha Disklavier grand piano at MIDI velocities 49, 80, and 96, and CC64 values 0, 64, 96, and 127. The audio comparisons used the CFX profile with room reverb muted. They describe a calibration to one instrument and pedal mapping. [Liang, Dataset for Analysing Effects of Piano Pedalling Techniques](https://doi.org/10.5281/zenodo.3242149)

Una corda shifts each string's contact toward less compacted felt, varying its stiffness, surface height, and compressible depth. On trichords the outer string gradually moves across the rounded shoulder and clears the hammer. On single- and double-string keys all strings still receive the blow. The geometry uses nominal grand piano regulation. [Steinway service manual](https://www.indyptg.org/PTG/SteinwayServiceManuals/Chp4.pdf#page=17)

## Roadmap

- 🟢 [Done] F1 audio engine, 88-key range, half-pedaling, soft pedal, and room and soundboard controls
- 🟢 [Done] Mac and iOS apps, external MIDI input, and AUv3
- 🟢 [Done] Adaptive Player, Piano, Effects and Monitor tabs with a fixed keyboard on Mac, iPad and iPhone
- 🟢 [Done] MIDI 2.0 note velocities and continuous damper input for the app and AUv3
- 🟢 [Done] Standard MIDI file import and playback with tempo changes and MIDI pedals
- 🟢 [Done] MIDI track assignment, hand-colored keys, and one-hand practice playback
- 🟢 [Done] Playback position, song length, and seeking with pedal restoration
- 🟢 [Done] Restore sounding notes and pedal tails when seeking through MIDI playback
- 🟢 [Done] Offline 24-bit stereo WAV export for MIDI files and the built-in demo
- 🟢 [Done] Persistent A/B comparison of standalone tone settings and per-key levels
- 🟢 [Done] Named tone preset files with import and export on Mac, iPhone and iPad
- 🟢 [Done] AUv3 factory reset, concert voicing presets, and user presets
- 🟢 [Done] AUv3 timed automation ramps for continuous sound controls
- 🟢 [Done] Adjustable key action, damper landing, and pedal response
- 🟢 [Done] Adjustable hammer strike point in the app and AUv3
- 🟢 [Done] Reference-guided attack pickup for the upper middle and lower treble registers
- 🟢 [Done] Touch-sensitive strike envelopes with residual string energy on repeats
- 🟢 [Done] Per-key hammer-speed calibration and independent key-return and damper impacts
- 🟢 [Done] Reference-guided sustain and partial decay across bass, middle, and treble
- 🟢 [Done] Reference-guided note release and half-pedal decay
- 🟢 [Done] Register-specific damper felt with motion-dependent half-pedal contact
- 🟢 [Done] Damper rail settling and string-driven friction on pedal release
- 🟢 [Done] Progressive una corda shift with per-string hammer contact
- 🟢 [Done] Repeated strokes follow each vibrating string through let-off and impact
- 🟢 [Done] Energy-dependent pitch relaxation after strong attacks
- 🟢 [Done] Separate bass, midrange, and treble cabinet resonance
- 🟢 [Done] Geometry-based early case reflections for player and audience
- 🟢 [Done] Position-dependent room reflections with a shared late reverb tail
- 🟢 [Done] Studio and three modeled concert hall reverbs in the app and AUv3
- 🟢 [Done] Coupled bridge, soundboard, and cast-iron plate profiles for CFX, D-274, and D-282
- 🟢 [Done] A4 reference pitch, adjustable stretch tuning, and three temperaments in the app and AUv3
- 🟢 [Done] Calibrate the radiated balance of CFX, D-274, and D-282 against matched performances. [Comparative piano recording project](https://www.udk-berlin.de/studium/tonmeister/aktivitaeten/betreute-projekte/fluegelforschung/)
- 🟢 [Done] Standalone string, bridge, and soundboard meters and stereo output spectrum
- 🟢 [Done] Calibrate repeated-note attack and pedal decay against controlled Disklavier recordings
- 🟠 [Next] Dedicated AUv3 editor
- 🔴 [Later] Measured body and microphone impulse responses
- ⭕️ [Pending] Physical MIDI hardware, additional DAW hosts, and on-device iPhone and iPad latency and listening tests
