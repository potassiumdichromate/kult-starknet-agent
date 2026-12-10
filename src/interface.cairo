use starknet::ContractAddress;
use starknet::account::Call;

/// The account entry points the Starknet protocol calls (SNIP-6), plus the deploy and
/// declare validators, which this account refuses.
#[starknet::interface]
pub trait IAccount<TState> {
    fn __validate__(self: @TState, calls: Array<Call>) -> felt252;
    fn __execute__(ref self: TState, calls: Array<Call>);
    fn is_valid_signature(self: @TState, hash: felt252, signature: Array<felt252>) -> felt252;
    fn __validate_declare__(self: @TState, class_hash: felt252) -> felt252;
    fn __validate_deploy__(
        self: @TState, class_hash: felt252, contract_address_salt: felt252, owner: ContractAddress,
    ) -> felt252;
}

/// Owner controls and views.
#[starknet::interface]
pub trait IAgentAccount<TState> {
    fn add_agent(
        ref self: TState,
        pubkey: felt252,
        token: ContractAddress,
        limit_per_period: u256,
        period_secs: u64,
        max_per_tx: u256,
        expires_at: u64,
    );
    fn set_limits(
        ref self: TState,
        pubkey: felt252,
        limit_per_period: u256,
        period_secs: u64,
        max_per_tx: u256,
        expires_at: u64,
    );
    fn revoke_agent(ref self: TState, pubkey: felt252);
    fn withdraw(ref self: TState, token: ContractAddress, to: ContractAddress, amount: u256);
    fn transfer_ownership(ref self: TState, new_owner: ContractAddress);

    fn get_agent(self: @TState, pubkey: felt252) -> AgentInfo;
    fn remaining(self: @TState, pubkey: felt252) -> u256;
    fn owner(self: @TState) -> ContractAddress;
}

#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub enum AgentStatus {
    Unknown,
    Active,
    Revoked,
    Expired,
}

/// Everything about one agent key, as `get_agent` returns it.
#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub struct AgentInfo {
    pub token: ContractAddress,
    pub limit_per_period: u256,
    pub period_secs: u64,
    pub max_per_tx: u256,
    pub expires_at: u64,
    /// Spent in the window that contains the current block time.
    pub spent_this_period: u256,
    /// Start of the window that contains the current block time.
    pub period_start: u64,
    pub status: AgentStatus,
}

/// Revert reasons. Short strings, so they show up readably in node errors.
pub mod Errors {
    pub const NOT_OWNER: felt252 = 'caller is not owner';
    pub const ZERO_ADDRESS: felt252 = 'zero address';
    pub const INVALID_CALLER: felt252 = 'invalid caller';
    pub const INVALID_TX_VERSION: felt252 = 'invalid tx version';
    pub const INVALID_SIGNATURE: felt252 = 'invalid signature';
    pub const UNKNOWN_AGENT: felt252 = 'unknown agent';
    pub const AGENT_EXISTS: felt252 = 'agent already exists';
    pub const AGENT_REVOKED: felt252 = 'agent revoked';
    pub const AGENT_EXPIRED: felt252 = 'agent expired';
    pub const CALL_NOT_ALLOWED: felt252 = 'call not allowed';
    pub const NO_CALLS: felt252 = 'no calls';
    pub const OVER_CAP: felt252 = 'over per-payment cap';
    pub const OVER_LIMIT: felt252 = 'over period limit';
    pub const BAD_POLICY: felt252 = 'invalid policy';
    pub const ALREADY_REVOKED: felt252 = 'already revoked';
    pub const DECLARE_REFUSED: felt252 = 'declare not allowed';
    pub const DEPLOY_ACCOUNT_REFUSED: felt252 = 'deploy via UDC only';
}
