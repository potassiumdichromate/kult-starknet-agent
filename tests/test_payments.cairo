//! Within the limit: the payment goes through, spent is recorded and an event is emitted.
//! Over the cap per payment: rejected.

use kult_agent::agent_account::AgentAccount;
use kult_agent::interface::{AgentStatus, Errors, IAgentAccountDispatcherTrait};
use snforge_std::{EventSpyAssertionsTrait, spy_events};
use crate::common::{
    CAP, FUNDING, LIMIT, ONE, Outcome, SHOP, START, SetupTrait, execute_as_agent, pay, setup,
};

#[test]
fn payment_within_limit_goes_through() {
    let s = setup();
    let mut spy = spy_events();

    assert_eq!(pay(@s, 3 * ONE), Outcome::Executed);

    assert_eq!(s.balance_of(SHOP()), 3 * ONE);
    assert_eq!(s.balance_of(s.account), FUNDING - 3 * ONE);

    let info = s.admin().get_agent(s.agent.public_key);
    assert_eq!(info.spent_this_period, 3 * ONE);
    assert_eq!(info.period_start, START);
    assert_eq!(info.status, AgentStatus::Active);
    assert_eq!(s.admin().remaining(s.agent.public_key), LIMIT - 3 * ONE);

    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    AgentAccount::Event::AgentSpent(
                        AgentAccount::AgentSpent {
                            pubkey: s.agent.public_key,
                            token: s.token,
                            to: SHOP(),
                            amount: 3 * ONE,
                            spent_in_period: 3 * ONE,
                        },
                    ),
                ),
            ],
        );
}

#[test]
fn payment_exactly_at_cap_goes_through() {
    let s = setup();
    assert_eq!(pay(@s, CAP), Outcome::Executed);
    assert_eq!(s.balance_of(SHOP()), CAP);
}

#[test]
fn payment_over_cap_is_rejected_at_validation() {
    let s = setup();
    assert_eq!(pay(@s, 5 * ONE), Outcome::Rejected(Errors::OVER_CAP));
    assert_eq!(pay(@s, CAP + 1), Outcome::Rejected(Errors::OVER_CAP));
    assert_eq!(s.balance_of(SHOP()), 0);
    assert_eq!(s.admin().remaining(s.agent.public_key), LIMIT);
}

#[test]
fn payment_over_cap_also_fails_in_execute() {
    let s = setup();
    let res = execute_as_agent(@s, array![crate::common::pay_call(@s, 5 * ONE)]);
    assert_eq!(res, Result::Err(Errors::OVER_CAP));
    assert_eq!(s.balance_of(SHOP()), 0);
}

#[test]
fn validation_does_not_record_spend() {
    let s = setup();
    let sig = crate::common::agent_signature(s.agent, crate::common::TX_HASH);
    crate::common::sign_tx(@s, sig.span());
    let res = s.protocol().__validate__(array![crate::common::pay_call(@s, 3 * ONE)]);
    assert_eq!(res, starknet::VALIDATED);
    // Validated but not executed: nothing recorded, nothing moved.
    assert_eq!(s.admin().remaining(s.agent.public_key), LIMIT);
    assert_eq!(s.balance_of(SHOP()), 0);
}

use kult_agent::interface::IAccountDispatcherTrait;
