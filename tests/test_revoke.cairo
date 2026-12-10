//! Revoked: rejected, and the owner's revoke is reflected immediately.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{
    AgentStatus, Errors, IAccountDispatcherTrait, IAgentAccountDispatcherTrait,
};
use snforge_std::{EventSpyAssertionsTrait, spy_events};
use crate::common::{
    ONE, Outcome, SHOP, SetupTrait, add_agent, agent_signature, as_owner, default_policy, deploy,
    execute_as_agent, pay, pay_call, setup,
};

#[test]
fn revoked_agent_is_rejected() {
    let s = setup();
    assert_eq!(pay(@s, 3 * ONE), Outcome::Executed);

    let mut spy = spy_events();
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::AgentRevoked(
                        AgentAccount::AgentRevoked { pubkey: s.agent.public_key },
                    ),
                ),
            ],
        );

    // Within the cap and the limit, and still refused.
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::AGENT_REVOKED));
    assert_eq!(s.balance_of(SHOP()), 3 * ONE);
}

#[test]
fn revoke_is_reflected_immediately() {
    let s = setup();
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);

    // Same block, no time passes.
    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.status, AgentStatus::Revoked);
    assert_eq!(s.admin().remaining(s.agent.public_key), 0);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_REVOKED));
}

#[test]
fn revoked_agent_also_fails_in_execute() {
    // A transaction validated just before the revoke still can't spend after it.
    let s = setup();
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    assert_eq!(
        execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]), Result::Err(Errors::AGENT_REVOKED),
    );
}

#[test]
fn revoked_agent_signature_is_no_longer_valid() {
    let s = deploy();
    let mut p = default_policy(@s);
    p.can_sign_messages = true;
    add_agent(@s, s.agent.public_key, p);
    let hash = 'some message';
    let sig = agent_signature(s.agent, hash);
    assert_eq!(s.protocol().is_valid_signature(hash, sig.clone()), starknet::VALIDATED);

    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    assert_eq!(s.protocol().is_valid_signature(hash, sig), 0);
}

#[test]
#[should_panic(expected: 'already revoked')]
fn revoking_twice_fails() {
    let s = setup();
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
}

#[test]
#[should_panic(expected: 'agent already exists')]
fn a_revoked_key_cannot_be_added_back() {
    let s = setup();
    as_owner(@s);
    s.admin().revoke_agent(s.agent.public_key);
    add_agent(@s, s.agent.public_key, default_policy(@s));
}
