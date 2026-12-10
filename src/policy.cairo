//! Limit and period maths for agent policies.
//!
//! Pure functions only: no storage, no syscalls. The account calls these from both
//! `__validate__` (with the hour-rounded clock the protocol gives validation) and
//! `__execute__` (with the exact clock).

/// Seconds the protocol rounds the block timestamp down to during validation.
pub const VALIDATION_CLOCK_GRANULARITY: u64 = 3600;

/// Start of the spending window that contains `now`.
///
/// Windows are aligned to the first window's start, so a period of 24 hours that began
/// at 09:00 always rolls over at 09:00, however long the agent was idle.
pub fn window_start(period_start: u64, period_secs: u64, now: u64) -> u64 {
    if now < period_start || period_secs == 0 {
        return period_start;
    }
    let elapsed_periods = (now - period_start) / period_secs;
    period_start + elapsed_periods * period_secs
}

/// Amount already spent in the window that contains `now`.
/// Zero once the window recorded in storage has rolled over.
pub fn spent_in_window(spent: u256, period_start: u64, period_secs: u64, now: u64) -> u256 {
    if window_start(period_start, period_secs, now) == period_start {
        spent
    } else {
        0
    }
}

/// What the agent may still spend in the window that contains `now`.
pub fn remaining(
    limit_per_period: u256, spent: u256, period_start: u64, period_secs: u64, now: u64,
) -> u256 {
    let used = spent_in_window(spent, period_start, period_secs, now);
    if used >= limit_per_period {
        0
    } else {
        limit_per_period - used
    }
}

/// Whether the key has expired at `now`. `expires_at == 0` means it never expires.
pub fn is_expired(expires_at: u64, now: u64) -> bool {
    expires_at != 0 && now >= expires_at
}

/// Conservative expiry check for validation, where `rounded_now` is the block time rounded
/// down to the hour. The real time can be up to an hour later, so the key is treated as
/// expired if it might have expired at any point in that hour. This can only make
/// validation stricter than execution, never looser.
pub fn may_be_expired(expires_at: u64, rounded_now: u64) -> bool {
    expires_at != 0 && rounded_now + VALIDATION_CLOCK_GRANULARITY > expires_at
}

/// The state a payment leaves behind: the window start and the total spent in it.
#[derive(Copy, Drop, Debug, PartialEq)]
pub struct SpendUpdate {
    pub period_start: u64,
    pub spent: u256,
}

/// Records `amount` against the window that contains `now`.
/// The caller must have checked `amount <= remaining(...)` first.
pub fn apply_spend(
    spent: u256, period_start: u64, period_secs: u64, now: u64, amount: u256,
) -> SpendUpdate {
    let start = window_start(period_start, period_secs, now);
    let used = if start == period_start {
        spent
    } else {
        0
    };
    SpendUpdate { period_start: start, spent: used + amount }
}
