//! Wrong signature or unknown key: rejected.

use kult_agent::interface::{Errors, IAccountDispatcherTrait};
use crate::common::{
    ONE, Outcome, SHOP, SetupTrait, add_agent, agent_signature, default_policy, deploy, other_key,
    pay_call, send, send_signed, setup,
};

#[test]
fn signature_over_another_hash_is_rejected() {
    let s = setup();
    let sig = agent_signature(s.agent, 'not this transaction');
    assert_eq!(
        send_signed(@s, sig.span(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::INVALID_SIGNATURE),
    );
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn unknown_key_is_rejected() {
    let s = setup();
    assert_eq!(
        send(@s, other_key(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::UNKNOWN_AGENT),
    );
}

#[test]
fn signature_claiming_another_agents_key_is_rejected() {
    // A second registered agent; the first agent's r, s under the second agent's key.
    let s = setup();
    let other = other_key();
    add_agent(@s, other.public_key, default_policy(@s));

    let sig = agent_signature(s.agent, crate::common::TX_HASH);
    let forged = array![other.public_key, *sig.at(1), *sig.at(2)];
    assert_eq!(
        send_signed(@s, forged.span(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::INVALID_SIGNATURE),
    );
}

#[test]
fn signature_without_the_key_prefix_is_rejected() {
    // A plain `[r, s]` signature, as a standard account would send.
    let s = setup();
    let sig = agent_signature(s.agent, crate::common::TX_HASH);
    let plain = array![*sig.at(1), *sig.at(2)];
    assert_eq!(
        send_signed(@s, plain.span(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::INVALID_SIGNATURE),
    );
}

#[test]
fn empty_signature_is_rejected() {
    let s = setup();
    assert_eq!(
        send_signed(@s, array![].span(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::INVALID_SIGNATURE),
    );
}

#[test]
fn is_valid_signature_checks_key_and_hash() {
    let s = deploy();
    let mut p = default_policy(@s);
    p.can_sign_messages = true;
    add_agent(@s, s.agent.public_key, p);
    let hash = 'agreement hash';
    assert_eq!(
        s.protocol().is_valid_signature(hash, agent_signature(s.agent, hash)), starknet::VALIDATED,
    );
    assert_eq!(s.protocol().is_valid_signature(hash, agent_signature(s.agent, 'other')), 0);
    assert_eq!(s.protocol().is_valid_signature(hash, agent_signature(other_key(), hash)), 0);
    assert_eq!(s.protocol().is_valid_signature(hash, array![]), 0);
}

#[test]
fn message_signing_is_off_by_default() {
    // An agent's signature on an off-chain message could authorise actions in other
    // protocols that this account's limits never see, so the owner has to opt in.
    let s = setup();
    let hash = 'agreement hash';
    assert_eq!(s.protocol().is_valid_signature(hash, agent_signature(s.agent, hash)), 0);
}

#[test]
fn message_signing_can_be_switched_off_again() {
    let s = deploy();
    let mut p = default_policy(@s);
    p.can_sign_messages = true;
    add_agent(@s, s.agent.public_key, p);
    let hash = 'agreement hash';
    assert_eq!(
        s.protocol().is_valid_signature(hash, agent_signature(s.agent, hash)), starknet::VALIDATED,
    );
    p.can_sign_messages = false;
    crate::common::as_owner(@s);
    kult_agent::interface::IAgentAccountDispatcherTrait::set_policy(
        s.admin(), s.agent.public_key, p,
    );
    assert_eq!(s.protocol().is_valid_signature(hash, agent_signature(s.agent, hash)), 0);
}
