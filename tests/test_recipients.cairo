//! Zero-value transfers, and optional recipient allow-listing.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{Errors, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcherTrait};
use snforge_std::{EventSpyAssertionsTrait, spy_events};
use crate::common::{
    ONE, OWNER, Outcome, SHOP, STRANGER, SetupTrait, as_caller, as_owner, assert_fails_with,
    default_policy, execute_as_agent, pay, pay_call, send, setup, setup_policy, transfer_call,
};

#[test]
fn zero_value_transfer_is_rejected() {
    let s = setup();
    assert_eq!(pay(@s, 0), Outcome::Rejected(Errors::ZERO_AMOUNT));
    assert_eq!(execute_as_agent(@s, array![pay_call(@s, 0)]), Result::Err(Errors::ZERO_AMOUNT));
    // Hidden inside a multicall, too.
    assert_eq!(
        send(@s, s.agent, array![pay_call(@s, 1 * ONE), pay_call(@s, 0)]),
        Outcome::Rejected(Errors::ZERO_AMOUNT),
    );
    assert_eq!(s.admin().get_agent(s.agent.public_key).payments_this_period, 0);
}

fn restricted() -> crate::common::Setup {
    let s = crate::common::deploy();
    let mut p = default_policy(@s);
    p.restrict_recipients = true;
    setup_policy(p)
}

#[test]
fn restricted_agent_can_pay_only_allow_listed_recipients() {
    let s = restricted();
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::RECIPIENT_NOT_ALLOWED));
    assert_eq!(
        execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]),
        Result::Err(Errors::RECIPIENT_NOT_ALLOWED),
    );

    let mut spy = spy_events();
    as_owner(@s);
    s.admin().set_recipient(s.agent.public_key, SHOP(), true);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::RecipientSet(
                        AgentAccount::RecipientSet {
                            pubkey: s.agent.public_key, recipient: SHOP(), allowed: true,
                        },
                    ),
                ),
            ],
        );
    assert!(s.admin().is_recipient_allowed(s.agent.public_key, SHOP()));
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);

    // Anyone else is still refused, alone or alongside the allowed one.
    assert_eq!(
        send(@s, s.agent, array![transfer_call(s.token, STRANGER(), 1 * ONE)]),
        Outcome::Rejected(Errors::RECIPIENT_NOT_ALLOWED),
    );
    assert_eq!(
        send(
            @s, s.agent, array![pay_call(@s, 1 * ONE), transfer_call(s.token, STRANGER(), 1 * ONE)],
        ),
        Outcome::Rejected(Errors::RECIPIENT_NOT_ALLOWED),
    );

    // Taken off the list: refused again.
    as_owner(@s);
    s.admin().set_recipient(s.agent.public_key, SHOP(), false);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::RECIPIENT_NOT_ALLOWED));
    assert_eq!(s.balance_of(SHOP()), 1 * ONE);
}

#[test]
fn allow_lists_are_per_agent() {
    let s = restricted();
    let other = crate::common::other_key();
    let mut p = default_policy(@s);
    p.restrict_recipients = true;
    crate::common::add_agent(@s, other.public_key, p);
    as_owner(@s);
    s.admin().set_recipient(s.agent.public_key, SHOP(), true);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
    assert_eq!(
        send(@s, other, array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::RECIPIENT_NOT_ALLOWED),
    );
}

#[test]
fn unrestricted_agent_can_pay_anyone() {
    let s = setup();
    assert_eq!(
        send(@s, s.agent, array![transfer_call(s.token, STRANGER(), 1 * ONE)]), Outcome::Executed
    );
    assert_eq!(
        send(@s, s.agent, array![transfer_call(s.token, OWNER(), 1 * ONE)]), Outcome::Executed
    );
}

#[test]
#[feature("safe_dispatcher")]
fn only_the_owner_edits_allow_lists() {
    let s = restricted();
    as_caller(@s, STRANGER());
    assert_fails_with(
        s.admin_safe().set_recipient(s.agent.public_key, STRANGER(), true), Errors::NOT_OWNER,
    );
    as_owner(@s);
    assert_fails_with(s.admin_safe().set_recipient('nobody', SHOP(), true), Errors::UNKNOWN_AGENT);
}
