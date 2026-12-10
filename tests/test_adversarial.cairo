//! Attacks a leaked or misbehaving agent key could try, and fuzzed invariants.

use kult_agent::interface::{Errors, IAccountSafeDispatcherTrait, IAgentAccountDispatcherTrait};
use openzeppelin_account::utils::QUERY_OFFSET;
use snforge_std::{start_cheat_block_timestamp_global, start_cheat_transaction_version};
use crate::common::{
    CAP, DAY, LIMIT, MAX_FEE, MAX_PAYMENTS, MAX_TIP, ONE, Outcome, SHOP, START, SetupTrait,
    agent_signature, execute_only, pay, pay_call, send, send_signed, set_fee, setup, sign_tx,
};

/// Signs as the agent, then switches the transaction to `version`, and runs validation.
#[feature("safe_dispatcher")]
fn validate_with_version(s: @crate::common::Setup, version: felt252) -> Result<(), felt252> {
    let sig = agent_signature(*s.agent, crate::common::TX_HASH);
    sign_tx(s, sig.span());
    start_cheat_transaction_version(*s.account, version);
    match s.protocol_safe().__validate__(array![pay_call(s, 1 * ONE)]) {
        Result::Ok(_) => Result::Ok(()),
        Result::Err(err) => Result::Err(*err.at(0)),
    }
}

#[test]
fn transactions_older_than_v3_are_refused() {
    // v1 and v2 transactions pay with `max_fee` instead of resource bounds and a tip, so the
    // fee caps couldn't see them.
    let s = setup();
    for version in array![0, 1, 2] {
        assert_eq!(validate_with_version(@s, version), Result::Err(Errors::INVALID_TX_VERSION));
        start_cheat_transaction_version(s.account, version);
        assert_eq!(
            execute_only(@s, array![pay_call(@s, 1 * ONE)]),
            Result::Err(Errors::INVALID_TX_VERSION),
        );
    }
    let query_v1: felt252 = (QUERY_OFFSET + 1).try_into().unwrap();
    assert_eq!(validate_with_version(@s, query_v1), Result::Err(Errors::INVALID_TX_VERSION));
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn fee_estimation_of_a_v3_transaction_is_allowed() {
    let s = setup();
    let query_v3: felt252 = (QUERY_OFFSET + 3).try_into().unwrap();
    assert_eq!(validate_with_version(@s, query_v3), Result::Ok(()));
}

#[test]
fn signatures_with_extra_elements_are_refused() {
    let s = setup();
    let mut sig = agent_signature(s.agent, crate::common::TX_HASH);
    sig.append(0);
    assert_eq!(
        send_signed(@s, sig.span(), array![pay_call(@s, 1 * ONE)]),
        Outcome::Rejected(Errors::INVALID_SIGNATURE),
    );
}

#[test]
fn the_largest_amount_is_refused_without_overflow() {
    let s = setup();
    let max: u256 = core::num::traits::Bounded::MAX;
    assert_eq!(pay(@s, max), Outcome::Rejected(Errors::OVER_CAP));
    // Two near-cap payments can't wrap the sum round to a small number either.
    assert_eq!(
        send(@s, s.agent, array![pay_call(@s, CAP), pay_call(@s, max)]),
        Outcome::Rejected(Errors::OVER_CAP),
    );
}

#[test]
fn the_largest_fee_bounds_are_refused_without_overflow() {
    let s = setup();
    set_fee(@s, core::num::traits::Bounded::MAX, core::num::traits::Bounded::MAX, 0);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_FEE_CAP));
    set_fee(@s, core::num::traits::Bounded::MAX, 0, MAX_TIP);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_FEE_CAP));
}

#[test]
fn splitting_a_big_payment_into_small_ones_hits_the_limits() {
    // Ten payments of 1 fit the 10-token limit but not the 5-payments-a-day cap.
    let s = setup();
    let mut i: u32 = 0;
    let mut executed: u32 = 0;
    while i < 10 {
        if pay(@s, 1 * ONE) == Outcome::Executed {
            executed += 1;
        }
        i += 1;
    }
    assert_eq!(executed, MAX_PAYMENTS);
    assert_eq!(s.balance_of(SHOP()), MAX_PAYMENTS.into() * ONE);
}

#[test]
fn waiting_for_the_next_window_gives_one_window_of_limit_not_two() {
    // Spend the limit just before the rollover, then again just after: 2 x limit over a
    // short span is the documented worst case for a fixed window. Never more.
    let s = setup();
    start_cheat_block_timestamp_global(START + DAY - crate::common::HOUR);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));
    start_cheat_block_timestamp_global(START + DAY);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_LIMIT));
    assert_eq!(s.balance_of(SHOP()), 2 * LIMIT);
}

/// The outcome the policy says a single payment of `amount` should have, given what was
/// already spent and paid this window.
fn expected(amount: u256, spent: u256, payments: u32) -> Outcome {
    if amount == 0 {
        Outcome::Rejected(Errors::ZERO_AMOUNT)
    } else if amount > CAP {
        Outcome::Rejected(Errors::OVER_CAP)
    } else if payments + 1 > MAX_PAYMENTS {
        Outcome::Rejected(Errors::OVER_PAYMENT_COUNT)
    } else if spent + amount > LIMIT {
        Outcome::Rejected(Errors::OVER_LIMIT)
    } else {
        Outcome::Executed
    }
}

#[test]
#[fuzzer(runs: 64)]
fn fuzz_payments_follow_the_policy(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64) {
    // Six payments between 0 and 6 tokens: every outcome matches the policy, and the
    // account never pays out more than the limit.
    let s = setup();
    let mut spent: u256 = 0;
    let mut payments: u32 = 0;
    for x in array![a, b, c, d, e, f] {
        let amount: u256 = (x % 6_000_001).into() * 1_000_000_000_000; // 0 to 6 tokens
        let want = expected(amount, spent, payments);
        assert_eq!(pay(@s, amount), want);
        if want == Outcome::Executed {
            spent += amount;
            payments += 1;
        }
    }
    assert!(spent <= LIMIT);
    assert_eq!(s.balance_of(SHOP()), spent);
    assert_eq!(s.admin().get_agent(s.agent.public_key).spent_this_period, spent);
}

#[test]
#[fuzzer(runs: 64)]
fn fuzz_fee_fields_follow_the_caps(l2_amount: u64, l2_price: u128, tip: u128) {
    let s = setup();
    let l2_amount = l2_amount % 2_000_000;
    let l2_price = l2_price % 1_000_000_000_000;
    let tip = tip % (2 * MAX_TIP);
    set_fee(@s, l2_amount, l2_price, tip);
    let max_fee: u256 = l2_amount.into() * (l2_price.into() + tip.into());
    let want = if tip > MAX_TIP {
        Outcome::Rejected(Errors::OVER_TIP_CAP)
    } else if max_fee > MAX_FEE.into() {
        Outcome::Rejected(Errors::OVER_FEE_CAP)
    } else {
        Outcome::Executed
    };
    assert_eq!(pay(@s, 1 * ONE), want);
}

#[test]
#[fuzzer(runs: 32)]
fn fuzz_anyone_but_the_agent_is_refused(secret: felt252) {
    // A random key never gets a payment through, whatever it signs.
    let s = setup();
    let secret = if secret == 0 || secret == crate::common::AGENT_SECRET {
        2
    } else {
        secret
    };
    // Keep the secret inside the curve order.
    let secret: u256 = secret
        .into() % 0x800000000000010ffffffffffffffffb781126dcae7b2321e66a241adc64d2f;
    if secret == 0 {
        return;
    }
    let key = crate::common::key_from(secret.try_into().unwrap());
    match send(@s, key, array![pay_call(@s, 1 * ONE)]) {
        Outcome::Rejected(_) => {},
        other => panic!("a random key got {:?}", other),
    }
    assert_eq!(s.balance_of(SHOP()), 0);
}
