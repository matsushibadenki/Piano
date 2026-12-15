#ifndef PIANO_F1_H
#define PIANO_F1_H

#include <stdbool.h>
#include <stdint.h>

typedef struct PianoF1 PianoF1;

typedef struct {
    float string_drive;
    float bridge_motion;
    float soundboard_radiation;
} PianoF1SignalPeaks;

PianoF1 * _Nonnull piano_f1_create(double sample_rate);
void piano_f1_destroy(PianoF1 * _Nonnull piano);
void piano_f1_note_on(PianoF1 * _Nonnull piano, uint32_t note, float velocity, bool soft);
void piano_f1_note_off(PianoF1 * _Nonnull piano, uint32_t note);
void piano_f1_note_off_with_velocity(PianoF1 * _Nonnull piano, uint32_t note, float velocity);
// Under playback pressure, fade out sympathetic-only strings and defer new ones.
void piano_f1_set_pedal_resonance(PianoF1 * _Nonnull piano, bool enabled);
void piano_f1_sustain(PianoF1 * _Nonnull piano, float position);
void piano_f1_soft_pedal(PianoF1 * _Nonnull piano, bool down);
void piano_f1_sostenuto(PianoF1 * _Nonnull piano, bool down, bool capture);
void piano_f1_set_key_level(PianoF1 * _Nonnull piano, uint32_t note, float db);
void piano_f1_all_off(PianoF1 * _Nonnull piano);
void piano_f1_set_parameter(PianoF1 * _Nonnull piano, uint32_t address, float amount);
void piano_f1_render(PianoF1 * _Nonnull piano, float * _Nonnull left,
                     float * _Nonnull right, uint32_t frames);
// Merge peak magnitudes into a caller-initialized snapshot.
void piano_f1_render_monitored(PianoF1 * _Nonnull piano, float * _Nonnull left,
                               float * _Nonnull right, uint32_t frames, PianoF1SignalPeaks * _Nonnull peaks);

#endif
