//! KULT agent account.
//!
//! An account contract that holds an agent's funds. The owner is a wallet address (the
//! player's own Starknet wallet) and manages agents with ordinary calls from that wallet.
//! Agents are Stark keys. An agent may only call `transfer` on its allow-listed token,
//! within a per-payment cap and a per-period limit, until it expires or the owner revokes it.
//!
//! Every rule is checked twice:
//! - in `__validate__`, read-only, with the hour-rounded clock validation sees, so a
//!   transaction that breaks a rule never reaches the chain and costs the owner no fee;
//! - in `__execute__`, with the exact clock, which also records the spend.
//!
//! There is no upgrade function: the rules can't be changed under an agent.

#[starknet::contract(account)]
pub mod AgentAccount {
    use core::num::traits::Zero;
    use openzeppelin_account::utils::{is_tx_version_valid, is_valid_stark_signature};
    use openzeppelin_interfaces::accounts::ISRC6_ID;
    use openzeppelin_interfaces::token::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
    use openzeppelin_introspection::src5::SRC5Component;
    use openzeppelin_utils::execution::execute_single_call;
    use starknet::account::Call;
    use starknet::storage::{
        Map, StorageMapReadAccess, StorageMapWriteAccess, StoragePointerReadAccess,
        StoragePointerWriteAccess,
    };
    use starknet::{ContractAddress, get_block_timestamp, get_caller_address, get_tx_info};
    use crate::interface::{AgentInfo, AgentStatus, Errors, IAccount, IAgentAccount};
    use crate::policy;

    component!(path: SRC5Component, storage: src5, event: SRC5Event);

    #[abi(embed_v0)]
    impl SRC5Impl = SRC5Component::SRC5Impl<ContractState>;
    impl SRC5InternalImpl = SRC5Component::InternalImpl<ContractState>;

    /// An agent's policy, as the owner set it.
    #[derive(Copy, Drop, Serde, starknet::Store)]
    pub struct Policy {
        pub token: ContractAddress,
        pub limit_per_period: u256,
        pub period_secs: u64,
        pub max_per_tx: u256,
        pub expires_at: u64,
        pub revoked: bool,
        pub exists: bool,
    }

    /// What the agent has spent, in the window starting at `period_start`.
    #[derive(Copy, Drop, Serde, starknet::Store)]
    pub struct Spend {
        pub period_start: u64,
        pub spent: u256,
    }

    #[storage]
    struct Storage {
        owner: ContractAddress,
        policies: Map<felt252, Policy>,
        spends: Map<felt252, Spend>,
        #[substorage(v0)]
        src5: SRC5Component::Storage,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        AgentAdded: AgentAdded,
        LimitsChanged: LimitsChanged,
        AgentRevoked: AgentRevoked,
        AgentSpent: AgentSpent,
        OwnershipTransferred: OwnershipTransferred,
        #[flat]
        SRC5Event: SRC5Component::Event,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentAdded {
        #[key]
        pub pubkey: felt252,
        pub token: ContractAddress,
        pub limit_per_period: u256,
        pub period_secs: u64,
        pub max_per_tx: u256,
        pub expires_at: u64,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct LimitsChanged {
        #[key]
        pub pubkey: felt252,
        pub limit_per_period: u256,
        pub period_secs: u64,
        pub max_per_tx: u256,
        pub expires_at: u64,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentRevoked {
        #[key]
        pub pubkey: felt252,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentSpent {
        #[key]
        pub pubkey: felt252,
        pub token: ContractAddress,
        pub to: ContractAddress,
        pub amount: u256,
        /// Total spent in the current window, this payment included.
        pub spent_in_period: u256,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct OwnershipTransferred {
        #[key]
        pub previous_owner: ContractAddress,
        #[key]
        pub new_owner: ContractAddress,
    }

    #[constructor]
    fn constructor(ref self: ContractState, owner: ContractAddress) {
        assert(owner.is_non_zero(), Errors::ZERO_ADDRESS);
        self.owner.write(owner);
        self.src5.register_interface(ISRC6_ID);
    }

    //
    // Protocol entry points
    //

    #[abi(embed_v0)]
    impl AccountImpl of IAccount<ContractState> {
        /// Accepts the transaction only if it is signed by a registered agent key and every
        /// call passes that agent's policy. Read-only: no storage writes, no external calls.
        fn __validate__(self: @ContractState, calls: Array<Call>) -> felt252 {
            let tx_info = get_tx_info().unbox();
            let pubkey = self.verify_agent_signature(tx_info.transaction_hash, tx_info.signature);
            // Validation sees the block time rounded down to the hour.
            self.check_payment(pubkey, calls.span(), get_block_timestamp(), false);
            starknet::VALIDATED
        }

        /// Repeats the policy checks with the exact clock, records the spend, then runs the
        /// transfers.
        fn __execute__(ref self: ContractState, calls: Array<Call>) {
            // Only the protocol may call this.
            assert(get_caller_address().is_zero(), Errors::INVALID_CALLER);
            assert(is_tx_version_valid(), Errors::INVALID_TX_VERSION);

            let signature = get_tx_info().unbox().signature;
            assert(signature.len() == 3, Errors::INVALID_SIGNATURE);
            let pubkey = *signature.at(0);

            let now = get_block_timestamp();
            let calls = calls.span();
            let (policy, spend, total) = self.check_payment(pubkey, calls, now, true);

            let update = policy::apply_spend(
                spend.spent, spend.period_start, policy.period_secs, now, total,
            );
            self
                .spends
                .write(pubkey, Spend { period_start: update.period_start, spent: update.spent });

            for call in calls {
                let (to, amount) = parse_transfer(call, policy.token);
                self
                    .emit(
                        AgentSpent {
                            pubkey, token: policy.token, to, amount, spent_in_period: update.spent,
                        },
                    );
            }
            for call in calls {
                let ret = execute_single_call(call);
                assert(ret.len() == 1 && *ret.at(0) == 1, 'transfer failed');
            }
        }

        /// Signatures are `[agent_pubkey, r, s]`. Valid only for an active agent key.
        fn is_valid_signature(
            self: @ContractState, hash: felt252, signature: Array<felt252>,
        ) -> felt252 {
            let signature = signature.span();
            if signature.len() != 3 {
                return 0;
            }
            let pubkey = *signature.at(0);
            let policy = self.policies.read(pubkey);
            if !policy.exists
                || policy.revoked
                || policy::is_expired(policy.expires_at, get_block_timestamp()) {
                return 0;
            }
            if is_valid_stark_signature(hash, pubkey, signature.slice(1, 2)) {
                starknet::VALIDATED
            } else {
                0
            }
        }

        /// Agents may not declare classes.
        fn __validate_declare__(self: @ContractState, class_hash: felt252) -> felt252 {
            core::panic_with_felt252(Errors::DECLARE_REFUSED)
        }

        /// The owner deploys this account through the Universal Deployer, never with a
        /// `deploy_account` transaction, which would be paid from the account's own funds.
        fn __validate_deploy__(
            self: @ContractState,
            class_hash: felt252,
            contract_address_salt: felt252,
            owner: ContractAddress,
        ) -> felt252 {
            core::panic_with_felt252(Errors::DEPLOY_ACCOUNT_REFUSED)
        }
    }

    //
    // Owner controls and views
    //

    #[abi(embed_v0)]
    impl AgentAccountImpl of IAgentAccount<ContractState> {
        fn add_agent(
            ref self: ContractState,
            pubkey: felt252,
            token: ContractAddress,
            limit_per_period: u256,
            period_secs: u64,
            max_per_tx: u256,
            expires_at: u64,
        ) {
            self.assert_only_owner();
            assert(pubkey != 0, Errors::BAD_POLICY);
            assert(token.is_non_zero(), Errors::ZERO_ADDRESS);
            assert(!self.policies.read(pubkey).exists, Errors::AGENT_EXISTS);
            let now = get_block_timestamp();
            assert_valid_limits(limit_per_period, period_secs, max_per_tx, expires_at, now);

            self
                .policies
                .write(
                    pubkey,
                    Policy {
                        token,
                        limit_per_period,
                        period_secs,
                        max_per_tx,
                        expires_at,
                        revoked: false,
                        exists: true,
                    },
                );
            self.spends.write(pubkey, Spend { period_start: now, spent: 0 });
            self
                .emit(
                    AgentAdded {
                        pubkey, token, limit_per_period, period_secs, max_per_tx, expires_at,
                    },
                );
        }

        /// Changes limits and expiry. Works on any agent, revoked included; it never
        /// un-revokes. Spending already recorded in the current window still counts.
        fn set_limits(
            ref self: ContractState,
            pubkey: felt252,
            limit_per_period: u256,
            period_secs: u64,
            max_per_tx: u256,
            expires_at: u64,
        ) {
            self.assert_only_owner();
            let mut policy = self.policies.read(pubkey);
            assert(policy.exists, Errors::UNKNOWN_AGENT);
            assert_valid_limits(
                limit_per_period, period_secs, max_per_tx, expires_at, get_block_timestamp(),
            );

            policy.limit_per_period = limit_per_period;
            policy.period_secs = period_secs;
            policy.max_per_tx = max_per_tx;
            policy.expires_at = expires_at;
            self.policies.write(pubkey, policy);
            self
                .emit(
                    LimitsChanged { pubkey, limit_per_period, period_secs, max_per_tx, expires_at },
                );
        }

        /// Permanent. Takes effect on the agent's next transaction.
        fn revoke_agent(ref self: ContractState, pubkey: felt252) {
            self.assert_only_owner();
            let mut policy = self.policies.read(pubkey);
            assert(policy.exists, Errors::UNKNOWN_AGENT);
            assert(!policy.revoked, Errors::ALREADY_REVOKED);
            policy.revoked = true;
            self.policies.write(pubkey, policy);
            self.emit(AgentRevoked { pubkey });
        }

        /// The owner can move funds out at any time, whatever state the agents are in.
        fn withdraw(
            ref self: ContractState, token: ContractAddress, to: ContractAddress, amount: u256,
        ) {
            self.assert_only_owner();
            assert(to.is_non_zero(), Errors::ZERO_ADDRESS);
            let ok = IERC20Dispatcher { contract_address: token }.transfer(to, amount);
            assert(ok, 'transfer failed');
        }

        fn transfer_ownership(ref self: ContractState, new_owner: ContractAddress) {
            self.assert_only_owner();
            assert(new_owner.is_non_zero(), Errors::ZERO_ADDRESS);
            let previous_owner = self.owner.read();
            self.owner.write(new_owner);
            self.emit(OwnershipTransferred { previous_owner, new_owner });
        }

        fn get_agent(self: @ContractState, pubkey: felt252) -> AgentInfo {
            let policy = self.policies.read(pubkey);
            let spend = self.spends.read(pubkey);
            let now = get_block_timestamp();
            let status = if !policy.exists {
                AgentStatus::Unknown
            } else if policy.revoked {
                AgentStatus::Revoked
            } else if policy::is_expired(policy.expires_at, now) {
                AgentStatus::Expired
            } else {
                AgentStatus::Active
            };
            AgentInfo {
                token: policy.token,
                limit_per_period: policy.limit_per_period,
                period_secs: policy.period_secs,
                max_per_tx: policy.max_per_tx,
                expires_at: policy.expires_at,
                spent_this_period: policy::spent_in_window(
                    spend.spent, spend.period_start, policy.period_secs, now,
                ),
                period_start: policy::window_start(spend.period_start, policy.period_secs, now),
                status,
            }
        }

        /// What the agent may still spend right now. Zero for an unknown, revoked or
        /// expired agent.
        fn remaining(self: @ContractState, pubkey: felt252) -> u256 {
            let policy = self.policies.read(pubkey);
            let now = get_block_timestamp();
            if !policy.exists || policy.revoked || policy::is_expired(policy.expires_at, now) {
                return 0;
            }
            let spend = self.spends.read(pubkey);
            policy::remaining(
                policy.limit_per_period, spend.spent, spend.period_start, policy.period_secs, now,
            )
        }

        fn owner(self: @ContractState) -> ContractAddress {
            self.owner.read()
        }
    }

    //
    // Internal
    //

    #[generate_trait]
    impl InternalImpl of InternalTrait {
        fn assert_only_owner(self: @ContractState) {
            assert(get_caller_address() == self.owner.read(), Errors::NOT_OWNER);
        }

        /// Checks `[agent_pubkey, r, s]` against `hash` and returns the agent's key.
        fn verify_agent_signature(
            self: @ContractState, hash: felt252, signature: Span<felt252>,
        ) -> felt252 {
            assert(signature.len() == 3, Errors::INVALID_SIGNATURE);
            let pubkey = *signature.at(0);
            assert(self.policies.read(pubkey).exists, Errors::UNKNOWN_AGENT);
            assert(
                is_valid_stark_signature(hash, pubkey, signature.slice(1, 2)),
                Errors::INVALID_SIGNATURE,
            );
            pubkey
        }

        /// Panics unless every call is an allowed transfer and the payment fits the policy.
        /// `exact_clock` is false during validation, where `now` is rounded down to the hour;
        /// the checks then lean strict. Returns the policy, the stored spend and the total.
        fn check_payment(
            self: @ContractState, pubkey: felt252, calls: Span<Call>, now: u64, exact_clock: bool,
        ) -> (Policy, Spend, u256) {
            let policy = self.policies.read(pubkey);
            assert(policy.exists, Errors::UNKNOWN_AGENT);
            assert(!policy.revoked, Errors::AGENT_REVOKED);
            let expired = if exact_clock {
                policy::is_expired(policy.expires_at, now)
            } else {
                policy::may_be_expired(policy.expires_at, now)
            };
            assert(!expired, Errors::AGENT_EXPIRED);
            assert(calls.len() > 0, Errors::NO_CALLS);

            let mut total: u256 = 0;
            for call in calls {
                let (_, amount) = parse_transfer(call, policy.token);
                assert(amount <= policy.max_per_tx, Errors::OVER_CAP);
                total += amount;
            }

            let spend = self.spends.read(pubkey);
            let left = policy::remaining(
                policy.limit_per_period, spend.spent, spend.period_start, policy.period_secs, now,
            );
            assert(total <= left, Errors::OVER_LIMIT);
            (policy, spend, total)
        }
    }

    /// The one call an agent may make: `transfer(recipient, amount)` on its own token.
    /// Anything else (`approve`, `transfer_from`, another token, another contract, extra
    /// calldata) is refused.
    fn parse_transfer(call: @Call, token: ContractAddress) -> (ContractAddress, u256) {
        let Call { to, selector, calldata } = *call;
        assert(to == token, Errors::CALL_NOT_ALLOWED);
        assert(selector == selector!("transfer"), Errors::CALL_NOT_ALLOWED);
        assert(calldata.len() == 3, Errors::CALL_NOT_ALLOWED);
        let mut data = calldata;
        let recipient: ContractAddress = Serde::deserialize(ref data)
            .expect(Errors::CALL_NOT_ALLOWED);
        let amount: u256 = Serde::deserialize(ref data).expect(Errors::CALL_NOT_ALLOWED);
        (recipient, amount)
    }

    fn assert_valid_limits(
        limit_per_period: u256, period_secs: u64, max_per_tx: u256, expires_at: u64, now: u64,
    ) {
        assert(limit_per_period > 0, Errors::BAD_POLICY);
        assert(period_secs > 0, Errors::BAD_POLICY);
        assert(max_per_tx > 0 && max_per_tx <= limit_per_period, Errors::BAD_POLICY);
        assert(expires_at == 0 || expires_at > now, Errors::BAD_POLICY);
    }
}
