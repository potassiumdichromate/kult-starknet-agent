//! Fee and tip caps, and cumulative fee drain.
//!
//! Every agent transaction is charged a fee from the account's STRK. The account caps the
//! most one transaction can be charged (its resource bounds plus tip), caps the tip, and
//! counts each transaction's maximum fee against a per-agent budget and a budget shared by
//! all agents.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{Errors, IAgentAccountDispatcherTrait};
use snforge_std::{EventSpyAssertionsTrait, spy_events, start_cheat_block_timestamp_global};
use crate::common::{
    DAY, FEE_BUDGET, MAX_FEE, MAX_TIP, ONE, ONE_FRI, OWNER, Outcome, SHOP, START, SetupTrait,
    add_agent, as_owner, default_policy, deploy, execute_as_agent, other_key, pay, pay_call, send,
    set_fee, set_max_fee, setup,
};

#[test]
fn payment_within_fee_caps_goes_through() {
    let s = setup();
    set_fee(@s, 1_000_000, 100_000_000_000, MAX_TIP); // 1e6 * (1e11 + 1e3) FRI, about 0.1 STRK
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
    assert_eq!(s.balance_of(SHOP()), 1 * ONE);
}

#[test]
fn tip_over_the_cap_is_rejected() {
    let s = setup();
    set_fee(@s, 1_000, 1, MAX_TIP + 1);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_TIP_CAP));
    assert_eq!(
        execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]), Result::Err(Errors::OVER_TIP_CAP)
    );
}

#[test]
fn fee_bound_over_the_cap_is_rejected() {
    let s = setup();
    set_max_fee(@s, MAX_FEE + 1_000_000);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_FEE_CAP));
    assert_eq!(
        execute_as_agent(@s, array![pay_call(@s, 1 * ONE)]), Result::Err(Errors::OVER_FEE_CAP)
    );
    set_max_fee(@s, MAX_FEE);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

#[test]
fn tip_counts_toward_the_fee_cap() {
    // Bounds alone are 0.6 STRK; a tip of 0.5 STRK worth of L2 gas takes it over 1 STRK.
    let s = setup();
    let mut p = default_policy(@s);
    p.max_tip = 1_000_000_000_000;
    as_owner(@s);
    s.admin().set_policy(s.agent.public_key, p);
    set_fee(@s, 1_000_000, 600_000_000_000, 500_000_000_000);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_FEE_CAP));
    set_fee(@s, 1_000_000, 600_000_000_000, 400_000_000_000);
    assert_eq!(pay(@s, 1 * ONE), Outcome::Executed);
}

#[test]
fn every_resource_counts_toward_the_fee_cap() {
    let s = setup();
    let bounds = array![
        starknet::ResourcesBounds {
            resource: 'L1_GAS', max_amount: 1_000, max_price_per_unit: 400_000_000_000_000
        },
        starknet::ResourcesBounds {
            resource: 'L2_GAS', max_amount: 1_000_000, max_price_per_unit: 400_000_000_000
        },
        starknet::ResourcesBounds {
            resource: 'L1_DATA', max_amount: 1_000, max_price_per_unit: 300_000_000_000_000
        },
    ];
    // 0.4 + 0.4 + 0.3 = 1.1 STRK
    snforge_std::start_cheat_resource_bounds(s.account, bounds.span());
    assert_eq!(pay(@s, 1 * ONE), Outcome::Rejected(Errors::OVER_FEE_CAP));
}

#[test]
fn cumulative_fees_are_capped_per_period() {
    // Each transaction can be charged up to 1 STRK; the daily budget is 3 STRK.
    let s = setup();
    set_max_fee(@s, MAX_FEE);
    let mut spy = spy_events();
    assert_eq!(pay(@s, 1), Outcome::Executed);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::FeeCounted(
                        AgentAccount::FeeCounted {
                            pubkey: s.agent.public_key,
                            max_fee: MAX_FEE.into(),
                            fees_in_period: MAX_FEE,
                        },
                    ),
                ),
            ],
        );
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(s.admin().get_agent(s.agent.public_key).fees_this_period, FEE_BUDGET);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_FEE_BUDGET));

    // A cheaper transaction still doesn't fit once the budget is used up.
    set_max_fee(@s, 1_000_000);
    assert_eq!(pay(@s, 1), Outcome::Rejected(Errors::OVER_FEE_BUDGET));

    // Next day, the budget is back.
    start_cheat_block_timestamp_global(START + DAY);
    set_max_fee(@s, MAX_FEE);
    assert_eq!(pay(@s, 1), Outcome::Executed);
}

#[test]
fn rejected_transactions_use_no_fee_budget() {
    let s = setup();
    set_max_fee(@s, MAX_FEE);
    assert_eq!(pay(@s, 5 * ONE), Outcome::Rejected(Errors::OVER_CAP));
    assert_eq!(pay(@s, 5 * ONE), Outcome::Rejected(Errors::OVER_CAP));
    assert_eq!(s.admin().get_agent(s.agent.public_key).fees_this_period, 0);
}

#[test]
fn shared_fee_budget_caps_all_agents_together() {
    // Two agents, each with a 3 STRK daily fee budget; together capped at 4 STRK.
    let s = deploy();
    as_owner(@s);
    s.admin().set_shared_fee_limit(4 * ONE_FRI, DAY);
    add_agent(@s, s.agent.public_key, default_policy(@s));
    let other = other_key();
    add_agent(@s, other.public_key, default_policy(@s));

    set_max_fee(@s, MAX_FEE);
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(pay(@s, 1), Outcome::Executed);
    assert_eq!(send(@s, other, array![pay_call(@s, 1)]), Outcome::Executed);
    // The second agent has used 1 of its own 3, but the shared 4 are gone.
    assert_eq!(
        send(@s, other, array![pay_call(@s, 1)]), Outcome::Rejected(Errors::OVER_SHARED_FEE_BUDGET),
    );
    assert_eq!(s.admin().get_shared_fee_limit().used_this_period, (4 * ONE_FRI).into());
}

#[test]
fn a_payment_the_account_cannot_cover_still_counts_its_fee() {
    // A transfer bigger than the balance passes validation (which can't read balances) and
    // would revert in execution, leaving its fee unrecorded. Instead the account skips the
    // transfer and records the fee, so repeated failing payments can't drain fees.
    let s = setup();
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 99 * ONE); // leaves 1 token
    set_max_fee(@s, MAX_FEE);

    let mut spy = spy_events();
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::PaymentSkipped(
                        AgentAccount::PaymentSkipped {
                            pubkey: s.agent.public_key,
                            needed: 2 * ONE + MAX_FEE.into(),
                            balance: 1 * ONE,
                        },
                    ),
                ),
            ],
        );
    assert_eq!(s.balance_of(SHOP()), 0);
    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.spent_this_period, 0);
    assert_eq!(info.payments_this_period, 1);
    assert_eq!(info.fees_this_period, MAX_FEE);

    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    // Budget used up: the next attempt is refused before it can cost anything.
    assert_eq!(pay(@s, 2 * ONE), Outcome::Rejected(Errors::OVER_FEE_BUDGET));
}

#[test]
fn the_fee_is_reserved_when_the_agent_pays_in_the_fee_token() {
    // 3 tokens left; paying 3 would leave nothing for a fee of up to 1.
    let s = setup();
    as_owner(@s);
    s.admin().withdraw(s.token, OWNER(), 97 * ONE);
    set_max_fee(@s, MAX_FEE);
    assert_eq!(pay(@s, 3 * ONE), Outcome::Executed);
    assert_eq!(s.balance_of(SHOP()), 0);
    assert_eq!(pay(@s, 2 * ONE), Outcome::Executed);
    assert_eq!(s.balance_of(SHOP()), 2 * ONE);
}
