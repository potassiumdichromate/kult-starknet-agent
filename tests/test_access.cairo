//! Owner functions called by anyone else: rejected.
//! The owner can withdraw and change policies regardless of agent state.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{
    AgentPolicy, AgentStatus, Errors, IAgentAccountDispatcherTrait,
    IAgentAccountSafeDispatcherTrait,
};
use snforge_std::{EventSpyAssertionsTrait, spy_events, start_cheat_block_timestamp_global};
use crate::common::{
    CAP, DAY, FUNDING, LIMIT, ONE, OWNER, Outcome, START, STRANGER, SetupTrait, add_agent,
    as_caller, as_owner, assert_fails_with, default_policy, deploy, other_key, pay, setup,
    setup_with,
};

#[test]
#[feature("safe_dispatcher")]
fn owner_functions_refuse_anyone_else() {
    let s = setup();
    let key = s.agent.public_key;
    let p = default_policy(@s);
    // A stranger, and the account itself (which is what an agent transaction would be).
    for who in array![STRANGER(), s.account] {
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().add_agent(other_key().public_key, p), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().set_policy(key, p), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().set_recipient(key, who, true), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().revoke_agent(key), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().set_paused(true), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().set_shared_limit(s.token, 1, DAY), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().set_shared_fee_limit(1, DAY), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().withdraw(s.token, who, 1 * ONE), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().transfer_ownership(who), Errors::NOT_OWNER);
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().cancel_ownership_transfer(), Errors::NOT_OWNER);
    }
    assert_eq!(s.admin().owner(), OWNER());
    assert_eq!(s.admin().get_agent(key).status, AgentStatus::Active);
    assert_eq!(s.balance_of(s.account), FUNDING);
}

#[test]
fn owner_can_withdraw_whatever_the_agent_state() {
    let s = setup();
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 10 * ONE);
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 10 * ONE);
    as_owner(@s);
    s.admin().set_paused(true);
    // Limits don't apply to the owner: more than an agent's daily limit, while paused.
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 50 * ONE);
    assert_eq!(s.balance_of(s.account), FUNDING - 70 * ONE);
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
fn owner_can_change_the_policy() {
    let s = setup();
    let key = s.agent.public_key;
    assert_eq!(pay(@s, 5 * ONE), Outcome::Rejected(Errors::OVER_CAP));

    let mut p = default_policy(@s);
    p.limit_per_period = 20 * ONE;
    p.max_per_payment = 6 * ONE;
    let mut spy = spy_events();
    as_owner(@s);
    s.admin().set_policy(key, p);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::PolicyChanged(
                        AgentAccount::PolicyChanged { pubkey: key, policy: p },
                    ),
                ),
            ],
        );

    assert_eq!(pay(@s, 5 * ONE), Outcome::Executed);
    assert_eq!(s.admin().remaining(key), 15 * ONE);

    // Lowering the limit below what's already spent leaves nothing for this window.
    p.limit_per_period = 4 * ONE;
    p.max_per_payment = 4 * ONE;
    as_owner(@s);
    s.admin().set_policy(key, p);
    assert_eq!(s.admin().remaining(key), 0);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));
}

#[test]
#[should_panic(expected: 'token is fixed')]
fn the_agent_token_cannot_change() {
    let s = setup();
    let mut p = default_policy(@s);
    p.token = s.other_token;
    as_owner(@s);
    s.admin().set_policy(s.agent.public_key, p);
}

#[test]
fn owner_can_change_a_revoked_agent_without_unrevoking_it() {
    let s = setup();
    let key = s.agent.public_key;
    as_owner(@s);
    s.admin().revoke_agent(key);
    let mut p = default_policy(@s);
    p.limit_per_period = 20 * ONE;
    as_owner(@s);
    s.admin().set_policy(key, p);
    let info = s.admin().get_agent(key);
    assert_eq!(info.policy.limit_per_period, 20 * ONE);
    assert_eq!(info.status, AgentStatus::Revoked);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_REVOKED));
}

#[test]
fn owner_can_extend_an_expired_agent() {
    let expires = START + DAY;
    let s = setup_with(LIMIT, DAY, CAP, expires);
    start_cheat_block_timestamp_global(expires + 1);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_EXPIRED));
    let mut p = default_policy(@s);
    p.expires_at = expires + 30 * DAY;
    as_owner(@s);
    s.admin().set_policy(s.agent.public_key, p);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

#[test]
fn add_agent_records_the_policy_and_emits() {
    let s = deploy();
    let key = other_key().public_key;
    let mut p = default_policy(@s);
    p.limit_per_period = 5 * ONE;
    p.max_per_payment = 1 * ONE;
    p.expires_at = START + DAY;
    let mut spy = spy_events();
    add_agent(@s, key, p);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::AgentAdded(
                        AgentAccount::AgentAdded { pubkey: key, policy: p }
                    ),
                ),
            ],
        );
    let info = s.admin().get_agent(key);
    assert_eq!(info.policy, p);
    assert_eq!(info.status, AgentStatus::Active);
    assert_eq!(info.spent_this_period, 0);
    assert_eq!(info.payments_this_period, 0);
    assert_eq!(info.fees_this_period, 0);
    assert_eq!(s.admin().remaining(key), 5 * ONE);
    assert_eq!(s.admin().get_agent('nobody').status, AgentStatus::Unknown);
}

#[test]
#[feature("safe_dispatcher")]
fn add_agent_rejects_bad_policies() {
    let s = deploy();
    let key = other_key().public_key;
    let base = default_policy(@s);
    let bad: Array<AgentPolicy> = array![
        AgentPolicy { period_secs: 0, ..base },
        AgentPolicy { limit_per_period: 0, max_per_payment: 0, ..base },
        AgentPolicy { max_per_payment: 0, ..base },
        AgentPolicy { max_per_payment: LIMIT + 1, ..base }, // cap over the limit
        AgentPolicy { max_payments_per_period: 0, ..base },
        AgentPolicy { max_fee_per_tx: 0, ..base },
        AgentPolicy { fee_limit_per_period: base.max_fee_per_tx - 1, ..base },
        AgentPolicy { expires_at: START, ..base }, // already expired
    ];
    for p in bad {
        as_owner(@s);
        assert_fails_with(s.admin_safe().add_agent(key, p), Errors::BAD_POLICY);
    }
    as_owner(@s);
    assert_fails_with(
        s.admin_safe().add_agent(key, AgentPolicy { token: 0.try_into().unwrap(), ..base }),
        Errors::ZERO_ADDRESS,
    );
    as_owner(@s);
    assert_fails_with(s.admin_safe().add_agent(0, base), Errors::BAD_POLICY);
}
