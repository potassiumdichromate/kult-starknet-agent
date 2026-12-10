//! Owner functions called by anyone else: rejected.
//! The owner can withdraw and change limits regardless of agent state.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{
    AgentStatus, Errors, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcherTrait,
};
use snforge_std::{EventSpyAssertionsTrait, spy_events, start_cheat_block_timestamp_global};
use crate::common::{
    CAP, DAY, FUNDING, LIMIT, ONE, OWNER, Outcome, SHOP, START, STRANGER, SetupTrait, as_caller,
    as_owner, other_key, pay, setup, setup_with,
};

fn assert_not_owner(res: Result<(), Array<felt252>>) {
    match res {
        Result::Ok(_) => panic!("expected the call to fail"),
        Result::Err(err) => assert_eq!(*err.at(0), Errors::NOT_OWNER),
    }
}

#[test]
#[feature("safe_dispatcher")]
fn owner_functions_refuse_anyone_else() {
    let s = setup();
    let key = s.agent.public_key;
    // A stranger, and the account itself (which is what an agent transaction would be).
    for who in array![STRANGER(), s.account] {
        as_caller(@s, who);
        assert_not_owner(
            s.admin_safe().add_agent(other_key().public_key, s.token, LIMIT, DAY, CAP, 0),
        );
        as_caller(@s, who);
        assert_not_owner(s.admin_safe().set_limits(key, 100 * ONE, DAY, 100 * ONE, 0));
        as_caller(@s, who);
        assert_not_owner(s.admin_safe().revoke_agent(key));
        as_caller(@s, who);
        assert_not_owner(s.admin_safe().withdraw(s.token, who, 1 * ONE));
        as_caller(@s, who);
        assert_not_owner(s.admin_safe().transfer_ownership(who));
    }
    assert_eq!(s.admin().owner(), OWNER());
    assert_eq!(s.admin().get_agent(key).status, AgentStatus::Active);
    assert_eq!(s.balance_of(s.account), FUNDING);
}

#[test]
fn owner_can_withdraw_whatever_the_agent_state() {
    let s = setup();
    // Active agent.
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 10 * ONE);
    // Revoked agent.
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 10 * ONE);
    assert_eq!(s.balance_of(OWNER()), 20 * ONE);
    // Limits don't apply to the owner: withdraw more than an agent's daily limit.
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 50 * ONE);
    assert_eq!(s.balance_of(OWNER()), 70 * ONE);
}

#[test]
fn owner_can_withdraw_when_the_agent_has_spent_its_limit() {
    let s = setup();
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), FUNDING - LIMIT);
    assert_eq!(s.balance_of(s.account), 0);
}

#[test]
fn owner_can_change_limits() {
    let s = setup();
    let key = s.agent.public_key;
    assert_eq!(pay(@s, 5 * ONE), Outcome::Rejected(Errors::OVER_CAP));

    let mut spy = spy_events();
    as_owner(@s);
    s.admin().set_limits(key, 20 * ONE, DAY, 6 * ONE, 0);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::LimitsChanged(
                        AgentAccount::LimitsChanged {
                            pubkey: key,
                            limit_per_period: 20 * ONE,
                            period_secs: DAY,
                            max_per_tx: 6 * ONE,
                            expires_at: 0,
                        },
                    ),
                ),
            ],
        );

    assert_eq!(pay(@s, 5 * ONE), Outcome::Executed);
    assert_eq!(s.admin().remaining(key), 15 * ONE);

    // Lowering the limit below what's already spent leaves nothing for this window.
    as_owner(@s);
    s.admin().set_limits(key, 4 * ONE, DAY, 4 * ONE, 0);
    assert_eq!(s.admin().remaining(key), 0);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));
}

#[test]
fn owner_can_change_limits_of_a_revoked_agent_without_unrevoking_it() {
    let s = setup();
    let key = s.agent.public_key;
    as_owner(@s);
    s.admin().revoke_agent(key);
    as_owner(@s);
    s.admin().set_limits(key, 20 * ONE, DAY, 6 * ONE, 0);
    let info = s.admin().get_agent(key);
    assert_eq!(info.limit_per_period, 20 * ONE);
    assert_eq!(info.status, AgentStatus::Revoked);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_REVOKED));
}

#[test]
fn owner_can_extend_an_expired_agent() {
    let expires = START + DAY;
    let s = setup_with(LIMIT, DAY, CAP, expires);
    start_cheat_block_timestamp_global(expires + 1);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_EXPIRED));
    as_owner(@s);
    s.admin().set_limits(s.agent.public_key, LIMIT, DAY, CAP, expires + 30 * DAY);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

#[test]
fn ownership_transfer_moves_control() {
    let s = setup();
    let new_owner = STRANGER();
    let mut spy = spy_events();
    as_owner(@s);
    s.admin().transfer_ownership(new_owner);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::OwnershipTransferred(
                        AgentAccount::OwnershipTransferred { previous_owner: OWNER(), new_owner },
                    ),
                ),
            ],
        );
    assert_eq!(s.admin().owner(), new_owner);

    as_caller(@s, new_owner);
    s.admin().revoke_agent(s.agent.public_key);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_REVOKED));
}

#[test]
#[feature("safe_dispatcher")]
fn old_owner_loses_control_after_transfer() {
    let s = setup();
    as_owner(@s);
    s.admin().transfer_ownership(STRANGER());
    as_owner(@s);
    assert_not_owner(s.admin_safe().revoke_agent(s.agent.public_key));
}

#[test]
fn add_agent_records_the_policy_and_emits() {
    let s = setup();
    let key = other_key().public_key;
    let mut spy = spy_events();
    as_owner(@s);
    s.admin().add_agent(key, s.token, 5 * ONE, 3_600, 1 * ONE, START + DAY);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::AgentAdded(
                        AgentAccount::AgentAdded {
                            pubkey: key,
                            token: s.token,
                            limit_per_period: 5 * ONE,
                            period_secs: 3_600,
                            max_per_tx: 1 * ONE,
                            expires_at: START + DAY,
                        },
                    ),
                ),
            ],
        );
    let info = s.admin().get_agent(key);
    assert_eq!(info.token, s.token);
    assert_eq!(info.limit_per_period, 5 * ONE);
    assert_eq!(info.max_per_tx, 1 * ONE);
    assert_eq!(info.status, AgentStatus::Active);
    assert_eq!(s.admin().remaining(key), 5 * ONE);
    assert_eq!(s.admin().get_agent('nobody').status, AgentStatus::Unknown);
}

#[test]
#[feature("safe_dispatcher")]
fn add_agent_rejects_bad_policies() {
    let s = setup();
    let key = other_key().public_key;
    let bad = array![
        (5 * ONE, 0_u64, 1 * ONE, 0_u64), // zero period
        (0, DAY, 0, 0), // zero limit
        (5 * ONE, DAY, 0, 0), // zero cap
        (5 * ONE, DAY, 6 * ONE, 0), // cap over the limit
        (5 * ONE, DAY, 1 * ONE, START), // already expired
    ];
    for (limit, period, cap, expires) in bad {
        as_owner(@s);
        match s.admin_safe().add_agent(key, s.token, limit, period, cap, expires) {
            Result::Ok(_) => panic!("bad policy accepted"),
            Result::Err(err) => assert_eq!(*err.at(0), Errors::BAD_POLICY),
        }
    }
    as_owner(@s);
    match s.admin_safe().add_agent(key, 0.try_into().unwrap(), LIMIT, DAY, CAP, 0) {
        Result::Ok(_) => panic!("zero token accepted"),
        Result::Err(err) => assert_eq!(*err.at(0), Errors::ZERO_ADDRESS),
    }
    assert_eq!(s.balance_of(SHOP()), 0);
}
