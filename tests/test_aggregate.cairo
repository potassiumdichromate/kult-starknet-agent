//! Aggregate limits: payments per period, and limits shared by every agent key.

use kult_agent::interface::{
    AgentStatus, Errors, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcherTrait,
};
use snforge_std::start_cheat_block_timestamp_global;
use crate::common::{
    CAP, DAY, LIMIT, MAX_PAYMENTS, ONE, Outcome, SHOP, START, SetupTrait, add_agent, as_owner,
    assert_fails_with, default_policy, deploy, other_key, pay, pay_call, send, setup,
};

#[test]
fn payments_per_period_are_capped() {
    let s = setup(); // 5 payments per day
    let mut i: u32 = 0;
    while i < MAX_PAYMENTS {
        assert_eq!(pay(@s, 1), Outcome::Executed);
        i += 1;
    }
    assert_eq!(s.admin().get_agent(s.agent.public_key).payments_this_period, MAX_PAYMENTS);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_PAYMENT_COUNT));
    start_cheat_block_timestamp_global(START + DAY);
    assert_eq!(pay(@s, 1), Outcome::Executed);
}

#[test]
fn each_transfer_in_a_multicall_counts_as_a_payment() {
    let s = setup();
    let six = array![
        pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1),
        pay_call(@s, 1),
    ];
    assert_eq!(send(@s, s.agent, six), Outcome::Rejected(Errors::OVER_PAYMENT_COUNT));
    let five = array![
        pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1), pay_call(@s, 1),
    ];
    assert_eq!(send(@s, s.agent, five), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_PAYMENT_COUNT));
}

#[test]
fn shared_limit_caps_all_agents_together() {
    // Two agents with 10 per day each; together they may spend 15 per day.
    let s = deploy();
    as_owner(@s);
    s.admin().set_shared_limit(s.token, 15 * ONE, DAY);
    add_agent(@s, s.agent.public_key, default_policy(@s));
    let other = other_key();
    add_agent(@s, other.public_key, default_policy(@s));

    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(send(@s, other, array![pay_call(@s, CAP)]), Outcome::Executed);
    // 12 spent in total. The second agent has 6 of its own left, but only 3 are shared.
    assert_eq!(s.admin().remaining(other.public_key), 3 * ONE);
    assert_eq!(
        send(@s, other, array![pay_call(@s, CAP)]), Outcome::Rejected(Errors::OVER_SHARED_LIMIT),
    );
    assert_eq!(send(@s, other, array![pay_call(@s, 3 * ONE)]), Outcome::Executed);
    assert_eq!(s.balance_of(SHOP()), 15 * ONE);
    assert_eq!(s.admin().get_shared_limit(s.token).used_this_period, 15 * ONE);

    start_cheat_block_timestamp_global(START + DAY);
    assert_eq!(send(@s, other, array![pay_call(@s, CAP)]), Outcome::Executed);
}

#[test]
fn adding_agents_never_raises_the_total() {
    // Ten agents at 10 per day each, shared limit 10: the account still can't lose more
    // than 10 a day, however many keys leak.
    let s = deploy();
    as_owner(@s);
    s.admin().set_shared_limit(s.token, LIMIT, DAY);
    let mut keys = array![];
    let mut i: felt252 = 1;
    while i != 11 {
        let key = crate::common::key_from(1000 + i);
        add_agent(@s, key.public_key, default_policy(@s));
        keys.append(key);
        i += 1;
    }
    let mut paid: u256 = 0;
    for key in keys {
        if send(@s, key, array![pay_call(@s, CAP)]) == Outcome::Executed {
            paid += CAP;
        }
    }
    assert!(paid <= LIMIT);
    assert_eq!(s.balance_of(SHOP()), paid);
}

#[test]
#[feature("safe_dispatcher")]
fn agents_need_shared_limits_first() {
    let s = deploy();
    let mut p = default_policy(@s);
    p.token = s.other_token; // no shared limit set for this token
    as_owner(@s);
    assert_fails_with(s.admin_safe().add_agent(other_key().public_key, p), Errors::NO_SHARED_LIMIT);
}

#[test]
fn remaining_is_the_smaller_of_own_and_shared() {
    let s = setup();
    assert_eq!(s.admin().remaining(s.agent.public_key), LIMIT);
    as_owner(@s);
    s.admin().set_shared_limit(s.token, 3 * ONE, DAY);
    assert_eq!(s.admin().remaining(s.agent.public_key), 3 * ONE);
    assert_eq!(pay(@s, CAP), Outcome::Rejected(Errors::OVER_SHARED_LIMIT));
}

#[test]
fn pause_stops_every_agent_and_can_be_undone() {
    let s = setup();
    let other = other_key();
    add_agent(@s, other.public_key, default_policy(@s));
    as_owner(@s);
    s.admin().set_paused(true);
    assert!(s.admin().is_paused());
    assert_eq!(s.admin().get_agent(s.agent.public_key).status, AgentStatus::Paused);
    assert_eq!(s.admin().remaining(s.agent.public_key), 0);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::PAUSED));
    assert_eq!(send(@s, other, array![pay_call(@s, 1)]), Outcome::Rejected(Errors::PAUSED));

    as_owner(@s);
    s.admin().set_paused(false);
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(send(@s, other, array![pay_call(@s, 1)]), Outcome::Executed);
}
