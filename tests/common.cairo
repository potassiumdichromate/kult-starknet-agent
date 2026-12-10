//! Shared setup and a small model of how the protocol runs a transaction:
//! `__validate__` first, and `__execute__` only if validation passed.

use kult_agent::interface::{
    IAccountDispatcher, IAccountSafeDispatcher, IAccountSafeDispatcherTrait,
    IAgentAccountDispatcher, IAgentAccountDispatcherTrait, IAgentAccountSafeDispatcher,
};
use openzeppelin_interfaces::token::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
use snforge_std::signature::KeyPairTrait;
use snforge_std::signature::stark_curve::{
    StarkCurveKeyPair, StarkCurveKeyPairImpl, StarkCurveSignerImpl,
};
use snforge_std::{
    CheatSpan, ContractClassTrait, DeclareResultTrait, cheat_caller_address, declare,
    start_cheat_block_timestamp_global, start_cheat_caller_address, start_cheat_signature,
    start_cheat_transaction_hash, start_cheat_transaction_version, stop_cheat_caller_address,
};
use starknet::ContractAddress;
use starknet::account::Call;

pub const ONE: u256 = 1_000_000_000_000_000_000; // 1 token, 18 decimals
pub const DAY: u64 = 86_400;
pub const HOUR: u64 = 3_600;
pub const START: u64 = 1_800_000_000; // an exact hour, so the rounded clock equals it
pub const LIMIT: u256 = 10 * ONE; // per day
pub const CAP: u256 = 4 * ONE; // per payment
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

/// Deploys a token and an agent account owned by OWNER, funds the account with 100 tokens,
/// and adds the agent with 10 per day and 4 per payment, never expiring.
pub fn setup() -> Setup {
    setup_with(LIMIT, DAY, CAP, 0)
}

pub fn setup_with(limit: u256, period_secs: u64, cap: u256, expires_at: u64) -> Setup {
    start_cheat_block_timestamp_global(START);

    let account_class = declare("AgentAccount").unwrap().contract_class();
    let (account, _) = account_class.deploy(@array![OWNER().into()]).unwrap();

    let token = deploy_token(account);
    let other_token = deploy_token(account);
    let agent = KeyPairTrait::from_secret_key(AGENT_SECRET);

    let s = Setup { account, token, other_token, agent };
    as_owner(@s);
    s.admin().add_agent(agent.public_key, token, limit, period_secs, cap, expires_at);
    s
}

fn deploy_token(holder: ContractAddress) -> ContractAddress {
    let token_class = declare("MockERC20").unwrap().contract_class();
    let mut calldata = array![];
    holder.serialize(ref calldata);
    FUNDING.serialize(ref calldata);
    let (token, _) = token_class.deploy(@calldata).unwrap();
    token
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

/// Puts a transaction's hash and signature where the account will read them.
pub fn sign_tx(s: @Setup, signature: Span<felt252>) {
    start_cheat_transaction_hash(*s.account, TX_HASH);
    start_cheat_signature(*s.account, signature);
    start_cheat_transaction_version(*s.account, 3);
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
