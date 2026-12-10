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
        self: @TState,
        class_hash: felt252,
        contract_address_salt: felt252,
        owner: ContractAddress,
        fee_token: ContractAddress,
    ) -> felt252;
}

/// What the owner allows one agent key to do. Amounts are in the token's smallest unit;
/// fees are in FRI (STRK's smallest unit), since v3 transactions pay fees in STRK.
#[derive(Copy, Drop, Serde, PartialEq, Debug, starknet::Store)]
pub struct AgentPolicy {
    /// The one token the agent may transfer. Fixed for the life of the key.
    pub token: ContractAddress,
    /// Cap on each transfer.
    pub max_per_payment: u256,
    /// Cap on the sum of transfers in one period.
    pub limit_per_period: u256,
    /// Cap on the number of transfers in one period.
    pub max_payments_per_period: u32,
    /// Length of the period, in seconds.
    pub period_secs: u64,
    /// Cap on the most a single transaction can be charged in fees, tip included.
    pub max_fee_per_tx: u128,
    /// Cap on the tip per unit of L2 gas.
    pub max_tip: u128,
    /// Cap on the fees counted in one period. Each transaction counts its maximum fee.
    pub fee_limit_per_period: u128,
    /// When the key stops working (Unix seconds). 0 means never.
    pub expires_at: u64,
    /// If true, the agent may pay only recipients the owner has allow-listed.
    pub restrict_recipients: bool,
    /// If true, `is_valid_signature` accepts the agent's signatures on off-chain messages.
    /// Off by default: a signature accepted there can authorise actions in other protocols
    /// that this account's limits don't see.
    pub can_sign_messages: bool,
}

#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub enum AgentStatus {
    Unknown,
    Active,
    Revoked,
    Expired,
    Paused,
}

/// Everything about one agent key, as `get_agent` returns it.
#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub struct AgentInfo {
    pub policy: AgentPolicy,
    pub status: AgentStatus,
    /// Start of the window that contains the current block time.
    pub period_start: u64,
    /// Used in that window.
    pub spent_this_period: u256,
    pub payments_this_period: u32,
    pub fees_this_period: u128,
}

/// A limit shared by every agent: per token for payments, or for fees.
#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub struct SharedLimitInfo {
    pub limit_per_period: u256,
    pub period_secs: u64,
    pub period_start: u64,
    pub used_this_period: u256,
}

/// Owner controls and views.
#[starknet::interface]
pub trait IAgentAccount<TState> {
    // Shared limits, across all agents.
    fn set_shared_limit(
        ref self: TState, token: ContractAddress, limit_per_period: u256, period_secs: u64,
    );
    fn set_shared_fee_limit(ref self: TState, limit_per_period: u128, period_secs: u64);

    // Agents.
    fn add_agent(ref self: TState, pubkey: felt252, policy: AgentPolicy);
    fn set_policy(ref self: TState, pubkey: felt252, policy: AgentPolicy);
    fn set_recipient(ref self: TState, pubkey: felt252, recipient: ContractAddress, allowed: bool);
    fn revoke_agent(ref self: TState, pubkey: felt252);
    fn set_paused(ref self: TState, paused: bool);

    // Funds and ownership.
    fn withdraw(ref self: TState, token: ContractAddress, to: ContractAddress, amount: u256);
    fn transfer_ownership(ref self: TState, new_owner: ContractAddress);
    fn accept_ownership(ref self: TState);
    fn cancel_ownership_transfer(ref self: TState);

    // Views.
    fn get_agent(self: @TState, pubkey: felt252) -> AgentInfo;
    fn remaining(self: @TState, pubkey: felt252) -> u256;
    fn is_recipient_allowed(self: @TState, pubkey: felt252, recipient: ContractAddress) -> bool;
    fn get_shared_limit(self: @TState, token: ContractAddress) -> SharedLimitInfo;
    fn get_shared_fee_limit(self: @TState) -> SharedLimitInfo;
    fn is_paused(self: @TState) -> bool;
    fn owner(self: @TState) -> ContractAddress;
    fn pending_owner(self: @TState) -> ContractAddress;
    fn fee_token(self: @TState) -> ContractAddress;
}

/// Revert reasons. Short strings, so they show up readably in node errors.
pub mod Errors {
    pub const NOT_OWNER: felt252 = 'caller is not owner';
    pub const NOT_PENDING_OWNER: felt252 = 'caller is not pending owner';
    pub const NO_PENDING_OWNER: felt252 = 'no pending owner';
    pub const BAD_NEW_OWNER: felt252 = 'invalid new owner';
    pub const ZERO_ADDRESS: felt252 = 'zero address';
    pub const INVALID_CALLER: felt252 = 'invalid caller';
    pub const INVALID_TX_VERSION: felt252 = 'invalid tx version';
    pub const INVALID_SIGNATURE: felt252 = 'invalid signature';
    pub const UNKNOWN_AGENT: felt252 = 'unknown agent';
    pub const AGENT_EXISTS: felt252 = 'agent already exists';
    pub const AGENT_REVOKED: felt252 = 'agent revoked';
    pub const AGENT_EXPIRED: felt252 = 'agent expired';
    pub const PAUSED: felt252 = 'agents paused';
    pub const CALL_NOT_ALLOWED: felt252 = 'call not allowed';
    pub const NO_CALLS: felt252 = 'no calls';
    pub const ZERO_AMOUNT: felt252 = 'zero amount';
    pub const RECIPIENT_NOT_ALLOWED: felt252 = 'recipient not allowed';
    pub const OVER_CAP: felt252 = 'over per-payment cap';
    pub const OVER_LIMIT: felt252 = 'over period limit';
    pub const OVER_PAYMENT_COUNT: felt252 = 'over payments per period';
    pub const OVER_SHARED_LIMIT: felt252 = 'over shared limit';
    pub const OVER_FEE_CAP: felt252 = 'over fee cap';
    pub const OVER_TIP_CAP: felt252 = 'over tip cap';
    pub const OVER_FEE_BUDGET: felt252 = 'over fee budget';
    pub const OVER_SHARED_FEE_BUDGET: felt252 = 'over shared fee budget';
    pub const BAD_POLICY: felt252 = 'invalid policy';
    pub const TOKEN_IS_FIXED: felt252 = 'token is fixed';
    pub const NO_SHARED_LIMIT: felt252 = 'set shared limit first';
    pub const NO_SHARED_FEE_LIMIT: felt252 = 'set shared fee limit first';
    pub const ALREADY_REVOKED: felt252 = 'already revoked';
    pub const DECLARE_REFUSED: felt252 = 'declare not allowed';
    pub const DEPLOY_ACCOUNT_REFUSED: felt252 = 'deploy via UDC only';
    pub const TRANSFER_FAILED: felt252 = 'transfer failed';
}
