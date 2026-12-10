//! Expired: rejected.

use kult_agent::interface::{AgentStatus, Errors, IAgentAccountDispatcherTrait};
use snforge_std::start_cheat_block_timestamp_global;
use crate::common::{
    CAP, DAY, HOUR, LIMIT, ONE, Outcome, START, execute_as_agent, pay, pay_call, setup_with,
};

const EXPIRES: u64 = START + 2 * DAY;

#[test]
fn agent_works_before_expiry() {
    let s = setup_with(LIMIT, DAY, CAP, EXPIRES);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

#[test]
fn expired_agent_is_rejected() {
    let s = setup_with(LIMIT, DAY, CAP, EXPIRES);
    start_cheat_block_timestamp_global(EXPIRES);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::AGENT_EXPIRED));
    assert_eq!(
        execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]), Result::Err(Errors::AGENT_EXPIRED)
    );

    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.status, AgentStatus::Expired);
    assert_eq!(s.admin().remaining(s.agent.public_key), 0);
}

#[test]
fn validation_treats_the_last_hour_as_expired() {
    // Validation sees the clock rounded down to the hour, so the real time may be up to an
    // hour later. In the last hour before expiry, validation refuses; execution, which sees
    // the exact clock, would still allow it.
    let s = setup_with(LIMIT, DAY, CAP, EXPIRES);
    start_cheat_block_timestamp_global(EXPIRES - HOUR + 1);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::AGENT_EXPIRED));
    assert_eq!(execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]), Result::Ok(()));

    // Exactly one hour before: the rounded clock can't reach expiry within the hour.
    start_cheat_block_timestamp_global(EXPIRES - HOUR);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

use crate::common::SetupTrait;
