//! Account plumbing: who may call `__execute__`, interface IDs, refused declare and
//! deploy-account transactions.

use kult_agent::interface::{Errors, IAccountDispatcherTrait, IAccountSafeDispatcherTrait};
use openzeppelin_interfaces::accounts::ISRC6_ID;
use openzeppelin_interfaces::introspection::{ISRC5Dispatcher, ISRC5DispatcherTrait, ISRC5_ID};
use snforge_std::{start_cheat_caller_address, stop_cheat_caller_address};
use crate::common::{
    ONE, OWNER, SHOP, STRANGER, SetupTrait, agent_signature, pay_call, setup, sign_tx,
};

#[test]
fn supports_src6_and_src5() {
    let s = setup();
    let src5 = ISRC5Dispatcher { contract_address: s.account };
    assert!(src5.supports_interface(ISRC6_ID));
    assert!(src5.supports_interface(ISRC5_ID));
    assert!(!src5.supports_interface('something else'));
}

#[test]
#[feature("safe_dispatcher")]
fn execute_refuses_non_protocol_callers() {
    // Another contract or the owner can't call `__execute__` to borrow the agent's allowance.
    let s = setup();
    let sig = agent_signature(s.agent, crate::common::TX_HASH);
    sign_tx(@s, sig.span());
    for who in array![STRANGER(), OWNER()] {
        start_cheat_caller_address(s.account, who);
        match s.protocol_safe().__execute__(array![pay_call(@s, 1 * ONE)]) {
            Result::Ok(_) => panic!("execute accepted a contract caller"),
            Result::Err(err) => assert_eq!(*err.at(0), Errors::INVALID_CALLER),
        }
        stop_cheat_caller_address(s.account);
    }
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
#[should_panic(expected: 'declare not allowed')]
fn declare_is_refused() {
    let s = setup();
    s.protocol().__validate_declare__(0x123);
}

#[test]
#[should_panic(expected: 'deploy via UDC only')]
fn deploy_account_is_refused() {
    let s = setup();
    s.protocol().__validate_deploy__(0x123, 0, OWNER(), s.token);
}
