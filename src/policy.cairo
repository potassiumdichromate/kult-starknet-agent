//! Limit, period, expiry and fee maths. Pure functions only: no storage, no syscalls.
//!
//! The account calls these from both `__validate__` (with the hour-rounded clock the
//! protocol gives validation) and `__execute__` (with the exact clock).

use starknet::ResourcesBounds;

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

/// Whether the window recorded at `period_start` is still the one that contains `now`.
pub fn same_window(period_start: u64, period_secs: u64, now: u64) -> bool {
    window_start(period_start, period_secs, now) == period_start
}

/// Amount already used in the window that contains `now`: zero once the recorded window
/// has rolled over.
pub fn spent_in_window(spent: u256, period_start: u64, period_secs: u64, now: u64) -> u256 {
    if same_window(period_start, period_secs, now) {
        spent
    } else {
        0
    }
}

/// What may still be used in the window that contains `now`.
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

/// The state a payment leaves behind: the window start and the total used in it.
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

/// The most a v3 transaction can be charged, in FRI (STRK's smallest unit):
/// every resource's `max_amount * max_price_per_unit`, plus `tip` per unit of L2 gas.
/// The protocol never charges more than this, so it is a safe upper bound to cap and to
/// count against fee budgets.
pub fn max_fee(resource_bounds: Span<ResourcesBounds>, tip: u128) -> u256 {
    let mut total: u256 = 0;
    let mut l2_gas: u64 = 0;
    for bound in resource_bounds {
        total += (*bound.max_amount).into() * (*bound.max_price_per_unit).into();
        if *bound.resource == 'L2_GAS' {
            l2_gas = *bound.max_amount;
        }
    }
    total + tip.into() * l2_gas.into()
}
