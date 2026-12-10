//! Two-step ownership transfer.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{Errors, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcherTrait};
use snforge_std::{EventSpyAssertionsTrait, spy_events};
use crate::common::{
    OWNER, Outcome, STRANGER, SetupTrait, ZERO, as_caller, as_owner, assert_fails_with, pay, setup,
};

fn NEW_OWNER() -> starknet::ContractAddress {
    'NEW_OWNER'.try_into().unwrap()
}

#[test]
fn ownership_moves_only_when_the_new_owner_accepts() {
    let s = setup();
    let mut spy = spy_events();
    as_owner(@s);
    s.admin().transfer_ownership(NEW_OWNER());
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::OwnershipTransferStarted(
                        AgentAccount::OwnershipTransferStarted {
                            previous_owner: OWNER(), new_owner: NEW_OWNER(),
                        },
                    ),
                ),
            ],
        );
    // Nothing has changed yet.
    assert_eq!(s.admin().owner(), OWNER());
    assert_eq!(s.admin().pending_owner(), NEW_OWNER());

    as_caller(@s, NEW_OWNER());
    s.admin().accept_ownership();
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::OwnershipTransferred(
                        AgentAccount::OwnershipTransferred {
                            previous_owner: OWNER(), new_owner: NEW_OWNER(),
                        },
                    ),
                ),
            ],
        );
    assert_eq!(s.admin().owner(), NEW_OWNER());
    assert_eq!(s.admin().pending_owner(), ZERO());

    as_caller(@s, NEW_OWNER());
    s.admin().revoke_agent(s.agent.public_key);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::AGENT_REVOKED));
}

#[test]
#[feature("safe_dispatcher")]
fn pending_owner_has_no_powers_before_accepting() {
    let s = setup();
    as_owner(@s);
    s.admin().transfer_ownership(NEW_OWNER());
    as_caller(@s, NEW_OWNER());
    assert_fails_with(s.admin_safe().revoke_agent(s.agent.public_key), Errors::NOT_OWNER);
    as_caller(@s, NEW_OWNER());
    assert_fails_with(s.admin_safe().withdraw(s.token, NEW_OWNER(), 1), Errors::NOT_OWNER);
}

#[test]
#[feature("safe_dispatcher")]
fn only_the_pending_owner_can_accept() {
    let s = setup();
    as_caller(@s, STRANGER());
    assert_fails_with(s.admin_safe().accept_ownership(), Errors::NO_PENDING_OWNER);
    as_owner(@s);
    s.admin().transfer_ownership(NEW_OWNER());
    for who in array![STRANGER(), OWNER(), s.account] {
        as_caller(@s, who);
        assert_fails_with(s.admin_safe().accept_ownership(), Errors::NOT_PENDING_OWNER);
    }
    assert_eq!(s.admin().owner(), OWNER());
}

#[test]
#[feature("safe_dispatcher")]
fn owner_can_cancel_or_replace_a_pending_transfer() {
    let s = setup();
    as_owner(@s);
    s.admin().transfer_ownership(NEW_OWNER());
    as_owner(@s);
    s.admin().transfer_ownership(STRANGER()); // replaces NEW_OWNER
    as_caller(@s, NEW_OWNER());
    assert_fails_with(s.admin_safe().accept_ownership(), Errors::NOT_PENDING_OWNER);

    as_owner(@s);
    s.admin().cancel_ownership_transfer();
    assert_eq!(s.admin().pending_owner(), ZERO());
    as_caller(@s, STRANGER());
    assert_fails_with(s.admin_safe().accept_ownership(), Errors::NO_PENDING_OWNER);
    as_owner(@s);
    assert_fails_with(s.admin_safe().cancel_ownership_transfer(), Errors::NO_PENDING_OWNER);
}

#[test]
#[feature("safe_dispatcher")]
fn ownership_cannot_go_to_zero_the_owner_or_the_account_itself() {
    // Owning itself would lock the account: it can only make agent transfers.
    let s = setup();
    for bad in array![ZERO(), OWNER(), s.account] {
        as_owner(@s);
        assert_fails_with(s.admin_safe().transfer_ownership(bad), Errors::BAD_NEW_OWNER);
    }
}

#[test]
#[feature("safe_dispatcher")]
fn old_owner_loses_control_after_the_transfer() {
    let s = setup();
    as_owner(@s);
    s.admin().transfer_ownership(NEW_OWNER());
    as_caller(@s, NEW_OWNER());
    s.admin().accept_ownership();
    as_owner(@s);
    assert_fails_with(s.admin_safe().revoke_agent(s.agent.public_key), Errors::NOT_OWNER);
    as_owner(@s);
    assert_fails_with(s.admin_safe().set_paused(true), Errors::NOT_OWNER);
}
