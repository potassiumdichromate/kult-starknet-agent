//! Over the limit per period, in one payment and across several: rejected.
//! After the period rolls over, the agent can spend again.
//! A multicall that sums over the limit: rejected.

use kult_agent::interface::{Errors, IAgentAccountDispatcherTrait};
use snforge_std::start_cheat_block_timestamp_global;
use crate::common::{
    CAP, DAY, HOUR, LIMIT, ONE, Outcome, SHOP, START, SetupTrait, execute_as_agent, pay, pay_call,
    send, setup, setup_with,
};

#[test]
fn one_payment_over_what_is_left_is_rejected() {
    // Cap equals the limit, so a single payment can be within the cap and still over the
    // limit once some of it is spent.
    let s = setup_with(10 * ONE, DAY, 10 * ONE, 0);
    assert_eq!(pay(@s, 8 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 3 * ONE), Outcome::Rejected(Errors::OVER_LIMIT));
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(s.admin().remaining(s.agent.public_key), 0);
}

#[test]
fn several_payments_over_the_limit_are_rejected() {
    let s = setup(); // 10 per day, 4 per payment
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Rejected(Errors::OVER_LIMIT));
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));
    assert_eq!(s.balance_of(SHOP()), LIMIT);
}

#[test]
fn over_limit_also_fails_in_execute() {
    let s = setup();
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(execute_as_agent(@s, array![pay_call(@s, CAP)]), Result::Err(Errors::OVER_LIMIT));
}

#[test]
fn spending_resets_when_the_period_rolls_over() {
    let s = setup();
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));

    // One second before the rollover: still blocked.
    start_cheat_block_timestamp_global(START + DAY - 1);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));

    // New day: the full limit is back.
    start_cheat_block_timestamp_global(START + DAY);
    assert_eq!(s.admin().remaining(s.agent.public_key), LIMIT);
    assert_eq!(pay(@s, CAP), Outcome::Executed);

    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.period_start, START + DAY);
    assert_eq!(info.spent_this_period, CAP);
    assert_eq!(s.balance_of(SHOP()), LIMIT + CAP);
}

#[test]
fn windows_stay_aligned_after_idle_periods() {
    let s = setup();
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    // Idle for three and a half days: the window is the fourth one, starting at START + 3 days.
    start_cheat_block_timestamp_global(START + 3 * DAY + 12 * HOUR);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.period_start, START + 3 * DAY);
    assert_eq!(info.spent_this_period, CAP);
}

#[test]
fn multicall_amounts_are_summed() {
    let s = setup();
    // 3 + 3 = 6, each within the cap and the sum within the limit.
    let calls = array![pay_call(@s, 3 * ONE), pay_call(@s, 3 * ONE)];
    assert_eq!(send(@s, s.agent, calls), Outcome::Executed);
    assert_eq!(s.admin().remaining(s.agent.public_key), 4 * ONE);
}

#[test]
fn multicall_summing_over_the_limit_is_rejected() {
    let s = setup();
    // Each call is within the 4 cap, but 4 + 4 + 4 = 12 is over the 10 limit.
    let calls = array![pay_call(@s, CAP), pay_call(@s, CAP), pay_call(@s, CAP)];
    assert_eq!(send(@s, s.agent, calls.clone()), Outcome::Rejected(Errors::OVER_LIMIT));
    assert_eq!(execute_as_agent(@s, calls), Result::Err(Errors::OVER_LIMIT));
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn multicall_with_one_call_over_the_cap_is_rejected() {
    let s = setup();
    let calls = array![pay_call(@s, 1 * ONE), pay_call(@s, 5 * ONE)];
    assert_eq!(send(@s, s.agent, calls), Outcome::Rejected(Errors::OVER_CAP));
}

#[test]
fn empty_multicall_is_rejected() {
    let s = setup();
    assert_eq!(send(@s, s.agent, array![]), Outcome::Rejected(Errors::NO_CALLS));
}
