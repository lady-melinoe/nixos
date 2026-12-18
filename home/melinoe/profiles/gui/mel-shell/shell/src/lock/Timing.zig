//! Naming convention: `*_ms` is a duration; `*_at_ms` is an offset on a timeline.
//!
//! Unlock timeline (t=0 is the moment the password is accepted). Stages overlap on purpose:
//!
//!   t=0        flash_peak_at_ms   doors_open_at_ms        flash_end_at_ms          doors_end
//!   |--glow rises--|--------glow dims---------------------------|
//!                                  |-------------------- doors open (doors_open_ms) --------|
//!
//! Only the `_at_ms` values and `doors_open_ms` are inputs; everything else is derived.

const Timing = @This();

/// Lock: doors close.
doors_close_ms: u32 = 1000,

/// Unlock: glow reaches full brightness.
flash_peak_at_ms: u32 = 280,
/// Unlock: glow has fully faded.
flash_end_at_ms: u32 = 1600,
/// Unlock: doors start opening (while the glow is still dimming).
doors_open_at_ms: u32 = 1100,
/// Unlock: how long the doors take to open from fully closed.
doors_open_ms: u32 = 2000,

/// Failed auth: glow rise then dim (sequential, not on the unlock timeline).
fail_rise_ms: u32 = 220,
fail_dim_ms: u32 = 1500,

fingerprint_timeout_ms: u32 = 15000,

pub fn flashRiseMs(t: Timing) u32 {
    return t.flash_peak_at_ms;
}

pub fn flashDimMs(t: Timing) u32 {
    return t.flash_end_at_ms - t.flash_peak_at_ms;
}

pub fn doorsEndAtMs(t: Timing) u32 {
    return t.doors_open_at_ms + t.doors_open_ms;
}

/// Total length of the unlock sequence.
pub fn unlockMs(t: Timing) u32 {
    return @max(t.flash_end_at_ms, t.doorsEndAtMs());
}

/// Rejects values the animation code cannot handle.
pub fn validate(t: Timing) error{FlashEndBeforePeak}!void {
    if (t.flash_end_at_ms < t.flash_peak_at_ms) return error.FlashEndBeforePeak;
}
