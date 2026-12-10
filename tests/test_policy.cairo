//! Unit tests for the pure limit and period maths.

use kult_agent::policy::{
    SpendUpdate, apply_spend, is_expired, may_be_expired, remaining, spent_in_window, window_start,
};

const DAY: u64 = 86_400;
const T0: u64 = 1_000_000;

#[test]
fn window_start_is_aligned_to_the_first_window() {
    assert_eq!(window_start(T0, DAY, T0), T0);
    assert_eq!(window_start(T0, DAY, T0 + DAY - 1), T0);
    assert_eq!(window_start(T0, DAY, T0 + DAY), T0 + DAY);
    assert_eq!(window_start(T0, DAY, T0 + 5 * DAY + 7), T0 + 5 * DAY);
}

#[test]
fn window_start_with_a_clock_behind_the_window_keeps_the_window() {
    // Validation's rounded clock can be earlier than the window start.
    assert_eq!(window_start(T0, DAY, T0 - 100), T0);
    assert_eq!(spent_in_window(7, T0, DAY, T0 - 100), 7);
}

#[test]
fn spent_resets_after_rollover() {
    assert_eq!(spent_in_window(7, T0, DAY, T0 + DAY - 1), 7);
    assert_eq!(spent_in_window(7, T0, DAY, T0 + DAY), 0);
}

#[test]
fn remaining_never_underflows() {
    assert_eq!(remaining(10, 3, T0, DAY, T0), 7);
    assert_eq!(remaining(10, 10, T0, DAY, T0), 0);
    // Limit lowered below what's already spent.
    assert_eq!(remaining(4, 10, T0, DAY, T0), 0);
    assert_eq!(remaining(4, 10, T0, DAY, T0 + DAY), 4);
}

#[test]
fn apply_spend_accumulates_within_a_window() {
    assert_eq!(apply_spend(3, T0, DAY, T0 + 10, 4), SpendUpdate { period_start: T0, spent: 7 });
}

#[test]
fn apply_spend_starts_a_new_window_after_rollover() {
    assert_eq!(
        apply_spend(9, T0, DAY, T0 + 2 * DAY + 5, 4),
        SpendUpdate { period_start: T0 + 2 * DAY, spent: 4 },
    );
}

#[test]
fn expiry() {
    assert!(!is_expired(0, T0)); // never expires
    assert!(!is_expired(T0 + 1, T0));
    assert!(is_expired(T0, T0));
    assert!(is_expired(T0, T0 + 1));
}

#[test]
fn rounded_clock_expiry_is_conservative() {
    let expires = T0 + 10_000;
    assert!(!may_be_expired(0, T0));
    // The real time may be anywhere in [rounded, rounded + 3600).
    assert!(!may_be_expired(expires, expires - 3_600));
    assert!(may_be_expired(expires, expires - 3_599));
    assert!(may_be_expired(expires, expires));
}

#[test]
fn rounded_clock_never_loosens_the_limit() {
    // Spent 10 of 10 in the window [T0, T0 + DAY). The real clock has just rolled over, but
    // validation sees a time up to an hour earlier, still in the old window: it refuses.
    let real_now = T0 + DAY + 10;
    let rounded = T0 + DAY - 3_590;
    assert_eq!(remaining(10, 10, T0, DAY, real_now), 10);
    assert_eq!(remaining(10, 10, T0, DAY, rounded), 0);
}
