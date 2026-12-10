//! Shared setup and a small model of how the protocol runs a transaction:
//! `__validate__` first, and `__execute__` only if validation passed.

use kult_agent::interface::{
    AgentPolicy, IAccountDispatcher, IAccountSafeDispatcher, IAccountSafeDispatcherTrait,
    IAgentAccountDispatcher, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcher,
};
use openzeppelin_interfaces::token::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
use snforge_std::signature::KeyPairTrait;
use snforge_std::signature::stark_curve::{
    StarkCurveKeyPair, StarkCurveKeyPairImpl, StarkCurveSignerImpl,
};
use snforge_std::{
    CheatSpan, ContractClassTrait, DeclareResultTrait, cheat_caller_address, declare,
    start_cheat_block_timestamp_global, start_cheat_caller_address, start_cheat_resource_bounds,
    start_cheat_signature, start_cheat_tip, start_cheat_transaction_hash,
    start_cheat_transaction_version, stop_cheat_caller_address,
};
use starknet::account::Call;
use starknet::{ContractAddress, ResourcesBounds};

pub const ONE: u256 = 1_000_000_000_000_000_000; // 1 token, 18 decimals
pub const ONE_FRI: u128 = 1_000_000_000_000_000_000; // 1 STRK of fees
pub const DAY: u64 = 86_400;
pub const HOUR: u64 = 3_600;
pub const START: u64 = 1_800_000_000; // an exact hour, so the rounded clock equals it
pub const LIMIT: u256 = 10 * ONE; // per day
pub const CAP: u256 = 4 * ONE; // per payment
pub const MAX_PAYMENTS: u32 = 5; // per day
pub const MAX_FEE: u128 = ONE_FRI; // per transaction
pub const MAX_TIP: u128 = 1_000; // per unit of L2 gas
pub const FEE_BUDGET: u128 = 3 * ONE_FRI; // per day
pub const SHARED_LIMIT: u256 = 100 * ONE; // per day, all agents
pub const SHARED_FEE_LIMIT: u128 = 10 * ONE_FRI; // per day, all agents
pub const FUNDING: u256 = 100 * ONE;
pub const AGENT_SECRET: felt252 = 0x4b554c545f4147454e545f31; // 'KULT_AGENT_1'
pub const OTHER_SECRET: felt252 = 0x4f54484552; // 'OTHER'
pub const TX_HASH: felt252 = 0x7478; // any value; the agent signs whatever the protocol hashes

pub fn OWNER() -> ContractAddress {
    'OWNER'.try_into().unwrap()
}
pub fn STRANGER() -> ContractAddress {
    'STRANGER'.try_into().unwrap()
}
pub fn SHOP() -> ContractAddress {
    'SHOP'.try_into().unwrap()
}
pub fn ZERO() -> ContractAddress {
    0.try_into().unwrap()
}

#[derive(Drop, Copy)]
pub struct Setup {
    pub account: ContractAddress,
    /// The agent's token, and the token fees are paid in.
    pub token: ContractAddress,
    pub other_token: ContractAddress,
    pub agent: StarkCurveKeyPair,
}

#[generate_trait]
pub impl SetupImpl of SetupTrait {
    fn admin(self: @Setup) -> IAgentAccountDispatcher {
        IAgentAccountDispatcher { contract_address: *self.account }
    }
    fn admin_safe(self: @Setup) -> IAgentAccountSafeDispatcher {
        IAgentAccountSafeDispatcher { contract_address: *self.account }
    }
    fn protocol(self: @Setup) -> IAccountDispatcher {
        IAccountDispatcher { contract_address: *self.account }
    }
    fn protocol_safe(self: @Setup) -> IAccountSafeDispatcher {
        IAccountSafeDispatcher { contract_address: *self.account }
    }
    fn balance_of(self: @Setup, who: ContractAddress) -> u256 {
        IERC20Dispatcher { contract_address: *self.token }.balance_of(who)
    }
}

/// Deploys two tokens and an agent account owned by OWNER, funds the account with 100 of
/// each, and sets the shared limits (100 tokens and 10 STRK of fees per day). No agent yet.
pub fn deploy() -> Setup {
    start_cheat_block_timestamp_global(START);

    let token = deploy_token();
    let other_token = deploy_token();

    let account_class = declare("AgentAccount").unwrap().contract_class();
    let (account, _) = account_class.deploy(@array![OWNER().into(), token.into()]).unwrap();

    fund(token, account, FUNDING);
    fund(other_token, account, FUNDING);

    let s = Setup {
        account, token, other_token, agent: KeyPairTrait::from_secret_key(AGENT_SECRET),
    };
    as_owner(@s);
    s.admin().set_shared_limit(token, SHARED_LIMIT, DAY);
    as_owner(@s);
    s.admin().set_shared_fee_limit(SHARED_FEE_LIMIT, DAY);
    s
}

/// The policy most tests use: 4 per payment, 10 and 5 payments per day, fees capped at
/// 1 STRK per transaction and 3 STRK per day, tips up to 1000, never expires.
pub fn default_policy(s: @Setup) -> AgentPolicy {
    AgentPolicy {
        token: *s.token,
        max_per_payment: CAP,
        limit_per_period: LIMIT,
        max_payments_per_period: MAX_PAYMENTS,
        period_secs: DAY,
        max_fee_per_tx: MAX_FEE,
        max_tip: MAX_TIP,
        fee_limit_per_period: FEE_BUDGET,
        expires_at: 0,
        restrict_recipients: false,
        can_sign_messages: false,
    }
}

pub fn add_agent(s: @Setup, pubkey: felt252, policy: AgentPolicy) {
    as_owner(s);
    s.admin().add_agent(pubkey, policy);
}

/// `deploy()` plus the main agent with `default_policy`.
pub fn setup() -> Setup {
    let s = deploy();
    add_agent(@s, s.agent.public_key, default_policy(@s));
    s
}

/// `setup()` with a different limit, period, cap and expiry.
pub fn setup_with(limit: u256, period_secs: u64, cap: u256, expires_at: u64) -> Setup {
    let s = deploy();
    let mut p = default_policy(@s);
    p.limit_per_period = limit;
    p.period_secs = period_secs;
    p.max_per_payment = cap;
    p.expires_at = expires_at;
    add_agent(@s, s.agent.public_key, p);
    s
}

/// `setup()` with a custom policy, built from `default_policy`.
pub fn setup_policy(policy: AgentPolicy) -> Setup {
    let s = deploy();
    add_agent(@s, s.agent.public_key, AgentPolicy { token: s.token, ..policy });
    s
}

fn deploy_token() -> ContractAddress {
    let token_class = declare("MockERC20").unwrap().contract_class();
    let mut calldata = array![];
    OWNER().serialize(ref calldata);
    (1000 * ONE).serialize(ref calldata);
    let (token, _) = token_class.deploy(@calldata).unwrap();
    token
}

pub fn fund(token: ContractAddress, to: ContractAddress, amount: u256) {
    cheat_caller_address(token, OWNER(), CheatSpan::TargetCalls(1));
    IERC20Dispatcher { contract_address: token }.transfer(to, amount);
}

/// Makes the next call to the account come from OWNER.
pub fn as_owner(s: @Setup) {
    cheat_caller_address(*s.account, OWNER(), CheatSpan::TargetCalls(1));
}

/// Makes the next call to the account come from `who`.
pub fn as_caller(s: @Setup, who: ContractAddress) {
    cheat_caller_address(*s.account, who, CheatSpan::TargetCalls(1));
}

pub fn other_key() -> StarkCurveKeyPair {
    KeyPairTrait::from_secret_key(OTHER_SECRET)
}

pub fn key_from(secret: felt252) -> StarkCurveKeyPair {
    KeyPairTrait::from_secret_key(secret)
}

pub fn transfer_call(token: ContractAddress, to: ContractAddress, amount: u256) -> Call {
    let mut calldata = array![];
    to.serialize(ref calldata);
    amount.serialize(ref calldata);
    Call { to: token, selector: selector!("transfer"), calldata: calldata.span() }
}

pub fn pay_call(s: @Setup, amount: u256) -> Call {
    transfer_call(*s.token, SHOP(), amount)
}

/// `[pubkey, r, s]` over `hash`.
pub fn agent_signature(key: StarkCurveKeyPair, hash: felt252) -> Array<felt252> {
    let (r, s) = key.sign(hash).unwrap();
    array![key.public_key, r, s]
}

/// Puts a v3 transaction's hash and signature where the account will read them.
pub fn sign_tx(s: @Setup, signature: Span<felt252>) {
    start_cheat_transaction_hash(*s.account, TX_HASH);
    start_cheat_signature(*s.account, signature);
    start_cheat_transaction_version(*s.account, 3);
}

/// Sets the fee fields of the transactions that follow: L2 gas bounds and a tip.
/// The most such a transaction can be charged is `l2_amount * (l2_price + tip)`.
pub fn set_fee(s: @Setup, l2_amount: u64, l2_price: u128, tip: u128) {
    let bounds = array![
        ResourcesBounds { resource: 'L1_GAS', max_amount: 0, max_price_per_unit: 0 },
        ResourcesBounds { resource: 'L2_GAS', max_amount: l2_amount, max_price_per_unit: l2_price },
        ResourcesBounds { resource: 'L1_DATA', max_amount: 0, max_price_per_unit: 0 },
    ];
    start_cheat_resource_bounds(*s.account, bounds.span());
    start_cheat_tip(*s.account, tip);
}

/// Sets transactions that follow to a maximum fee of exactly `fee` FRI, no tip.
pub fn set_max_fee(s: @Setup, fee: u128) {
    // 1e6 L2 gas at `fee / 1e6` each; callers pass multiples of 1e6.
    set_fee(s, 1_000_000, fee / 1_000_000, 0);
}

/// What happened to a transaction.
#[derive(Drop, Copy, PartialEq, Debug)]
pub enum Outcome {
    /// Validated and executed: on-chain and successful.
    Executed,
    /// Refused by `__validate__`: never on-chain, no fee.
    Rejected: felt252,
    /// Passed validation but reverted in `__execute__`: on-chain, fee paid.
    Reverted: felt252,
}

/// Runs a transaction the way the protocol does, signed by `key`.
pub fn send(s: @Setup, key: StarkCurveKeyPair, calls: Array<Call>) -> Outcome {
    let signature = agent_signature(key, TX_HASH);
    send_signed(s, signature.span(), calls)
}

#[feature("safe_dispatcher")]
pub fn send_signed(s: @Setup, signature: Span<felt252>, calls: Array<Call>) -> Outcome {
    sign_tx(s, signature);
    match s.protocol_safe().__validate__(calls.clone()) {
        Result::Ok(_) => {},
        Result::Err(err) => { return Outcome::Rejected(*err.at(0)); },
    }
    match execute_only(s, calls) {
        Result::Ok(_) => Outcome::Executed,
        Result::Err(err) => Outcome::Reverted(err),
    }
}

/// Calls `__execute__` directly, as the protocol, skipping validation. Used to show that
/// execution enforces the rules on its own too.
#[feature("safe_dispatcher")]
pub fn execute_only(s: @Setup, calls: Array<Call>) -> Result<(), felt252> {
    start_cheat_caller_address(*s.account, ZERO());
    let res = s.protocol_safe().__execute__(calls);
    stop_cheat_caller_address(*s.account);
    match res {
        Result::Ok(_) => Result::Ok(()),
        Result::Err(err) => Result::Err(*err.at(0)),
    }
}

/// Signs as the main agent and calls `__execute__` only.
pub fn execute_as_agent(s: @Setup, calls: Array<Call>) -> Result<(), felt252> {
    let signature = agent_signature(*s.agent, TX_HASH);
    sign_tx(s, signature.span());
    execute_only(s, calls)
}

pub fn pay(s: @Setup, amount: u256) -> Outcome {
    send(s, *s.agent, array![pay_call(s, amount)])
}

/// Panics with the expected reason unless `res` failed with it.
pub fn assert_fails_with<T, +Drop<T>>(res: Result<T, Array<felt252>>, reason: felt252) {
    match res {
        Result::Ok(_) => panic!("expected the call to fail with {}", reason),
        Result::Err(err) => assert_eq!(*err.at(0), reason),
    }
}
