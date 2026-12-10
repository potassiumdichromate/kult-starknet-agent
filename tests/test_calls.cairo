//! Agent calls `approve`, `transfer_from`, another token or another contract: rejected.

use kult_agent::interface::Errors;
use starknet::account::Call;
use crate::common::{
    ONE, OWNER, Outcome, SHOP, STRANGER, SetupTrait, execute_as_agent, pay_call, send, setup,
    transfer_call,
};

fn call(to: starknet::ContractAddress, selector: felt252, calldata: Array<felt252>) -> Call {
    Call { to, selector, calldata: calldata.span() }
}

fn assert_refused(s: @crate::common::Setup, calls: Array<Call>) {
    assert_eq!(send(s, *s.agent, calls.clone()), Outcome::Rejected(Errors::CALL_NOT_ALLOWED));
    assert_eq!(execute_as_agent(s, calls), Result::Err(Errors::CALL_NOT_ALLOWED));
}

#[test]
fn approve_is_refused() {
    let s = setup();
    let spender: felt252 = STRANGER().into();
    assert_refused(@s, array![call(s.token, selector!("approve"), array![spender, 1, 0])]);
}

#[test]
fn increase_allowance_is_refused() {
    let s = setup();
    let spender: felt252 = STRANGER().into();
    assert_refused(
        @s, array![call(s.token, selector!("increase_allowance"), array![spender, 1, 0])],
    );
}

#[test]
fn transfer_from_is_refused() {
    let s = setup();
    let from: felt252 = s.account.into();
    let to: felt252 = SHOP().into();
    assert_refused(@s, array![call(s.token, selector!("transfer_from"), array![from, to, 1, 0])]);
}

#[test]
fn camel_case_transfer_is_refused() {
    // Only the exact `transfer` selector is allowed.
    let s = setup();
    let to: felt252 = SHOP().into();
    assert_refused(@s, array![call(s.token, selector!("transferFrom"), array![to, 1, 0])]);
}

#[test]
fn transfer_of_another_token_is_refused() {
    let s = setup();
    assert_refused(@s, array![transfer_call(s.other_token, SHOP(), 1 * ONE)]);
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn calls_to_the_account_itself_are_refused() {
    // The agent can't reach the owner functions through its own transactions.
    let s = setup();
    let token: felt252 = s.token.into();
    let shop: felt252 = SHOP().into();
    assert_refused(@s, array![call(s.account, selector!("withdraw"), array![token, shop, 1, 0])]);
    assert_refused(@s, array![call(s.account, selector!("transfer"), array![shop, 1, 0])]);
    let owner: felt252 = OWNER().into();
    assert_refused(@s, array![call(s.account, selector!("transfer_ownership"), array![owner])]);
}

#[test]
fn calls_to_another_contract_are_refused() {
    let s = setup();
    let shop: felt252 = SHOP().into();
    assert_refused(@s, array![call(STRANGER(), selector!("transfer"), array![shop, 1, 0])]);
}

#[test]
fn transfer_with_extra_calldata_is_refused() {
    let s = setup();
    let shop: felt252 = SHOP().into();
    assert_refused(@s, array![call(s.token, selector!("transfer"), array![shop, 1, 0, 0])]);
}

#[test]
fn malformed_amount_is_refused() {
    // The low limb of a u256 must fit in 128 bits.
    let s = setup();
    let shop: felt252 = SHOP().into();
    let too_big: felt252 = 0x100000000000000000000000000000000;
    assert_refused(@s, array![call(s.token, selector!("transfer"), array![shop, too_big, 0])]);
}

#[test]
fn one_bad_call_sinks_the_whole_multicall() {
    let s = setup();
    let spender: felt252 = STRANGER().into();
    assert_refused(
        @s,
        array![pay_call(@s, 1 * ONE), call(s.token, selector!("approve"), array![spender, 1, 0])],
    );
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn transfer_to_the_zero_address_is_refused() {
    let s = setup();
    assert_refused(@s, array![transfer_call(s.token, crate::common::ZERO(), 1 * ONE)]);
}
