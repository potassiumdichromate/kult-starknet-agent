//! KULT agent account.
//!
//! An account contract that holds agents' funds. The owner is a wallet address (the
//! player's own Starknet wallet) and manages agents with ordinary calls from that wallet.
//! Agents are Stark keys. An agent may only call `transfer` on its allow-listed token, and
//! every transaction it signs must fit its policy and the limits shared by all agents:
//!
//! - per transfer: non-zero, within the per-payment cap, to an allow-listed recipient if
//!   the owner restricted recipients;
//! - per period: the sum of transfers, the number of transfers and the fees counted;
//! - per transaction: the maximum fee it can be charged and its tip;
//! - across all agents: a payment limit per token and a fee budget, both per period;
//! - always: the key is registered, not revoked, not expired, and agents aren't paused.
//!
//! Every rule is checked twice:
//! - in `__validate__`, read-only, with the hour-rounded clock validation sees, so a
//!   transaction that breaks a rule never reaches the chain and costs no fee;
//! - in `__execute__`, with the exact clock, which also records what was used.
//!
//! Fees are counted at their maximum (from the transaction's resource bounds and tip),
//! because the account can't see the final fee. There is no upgrade function: the rules
//! can't be changed under an agent.

#[starknet::contract(account)]
pub mod AgentAccount {
    use core::num::traits::Zero;
    use openzeppelin_account::utils::{QUERY_OFFSET, is_valid_stark_signature};
    use openzeppelin_interfaces::accounts::ISRC6_ID;
    use openzeppelin_interfaces::token::erc20::{IERC20Dispatcher, IERC20DispatcherTrait};
    use openzeppelin_introspection::src5::SRC5Component;
    use openzeppelin_utils::execution::execute_single_call;
    use starknet::account::Call;
    use starknet::storage::{
        Map, StorageMapReadAccess, StorageMapWriteAccess, StoragePointerReadAccess,
        StoragePointerWriteAccess,
    };
    use starknet::{
        ContractAddress, get_block_timestamp, get_caller_address, get_contract_address, get_tx_info,
    };
    use crate::interface::{
        AgentInfo, AgentPolicy, AgentStatus, Errors, IAccount, IAgentAccount, SharedLimitInfo,
    };
    use crate::policy;

    component!(path: SRC5Component, storage: src5, event: SRC5Event);

    #[abi(embed_v0)]
    impl SRC5Impl = SRC5Component::SRC5Impl<ContractState>;
    impl SRC5InternalImpl = SRC5Component::InternalImpl<ContractState>;

    /// An agent key and its policy.
    #[derive(Copy, Drop, Serde, starknet::Store)]
    pub struct AgentRecord {
        pub policy: AgentPolicy,
        pub revoked: bool,
        pub exists: bool,
    }

    /// What an agent used in the window starting at `period_start`.
    #[derive(Copy, Drop, Serde, starknet::Store)]
    pub struct Usage {
        pub period_start: u64,
        pub spent: u256,
        pub payments: u32,
        pub fees: u128,
    }

    /// A limit shared by all agents, and what they used of it in the current window.
    #[derive(Copy, Drop, Serde, starknet::Store)]
    pub struct Shared {
        pub limit_per_period: u256,
        pub period_secs: u64,
        pub period_start: u64,
        pub used: u256,
    }

    #[storage]
    struct Storage {
        owner: ContractAddress,
        pending_owner: ContractAddress,
        fee_token: ContractAddress,
        paused: bool,
        agents: Map<felt252, AgentRecord>,
        usage: Map<felt252, Usage>,
        recipients: Map<(felt252, ContractAddress), bool>,
        shared: Map<ContractAddress, Shared>,
        shared_fee: Shared,
        #[substorage(v0)]
        src5: SRC5Component::Storage,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        AgentAdded: AgentAdded,
        PolicyChanged: PolicyChanged,
        RecipientSet: RecipientSet,
        AgentRevoked: AgentRevoked,
        PausedSet: PausedSet,
        SharedLimitSet: SharedLimitSet,
        SharedFeeLimitSet: SharedFeeLimitSet,
        AgentSpent: AgentSpent,
        FeeCounted: FeeCounted,
        PaymentSkipped: PaymentSkipped,
        OwnershipTransferStarted: OwnershipTransferStarted,
        OwnershipTransferCancelled: OwnershipTransferCancelled,
        OwnershipTransferred: OwnershipTransferred,
        #[flat]
        SRC5Event: SRC5Component::Event,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentAdded {
        #[key]
        pub pubkey: felt252,
        pub policy: AgentPolicy,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct PolicyChanged {
        #[key]
        pub pubkey: felt252,
        pub policy: AgentPolicy,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct RecipientSet {
        #[key]
        pub pubkey: felt252,
        pub recipient: ContractAddress,
        pub allowed: bool,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentRevoked {
        #[key]
        pub pubkey: felt252,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct PausedSet {
        pub paused: bool,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct SharedLimitSet {
        #[key]
        pub token: ContractAddress,
        pub limit_per_period: u256,
        pub period_secs: u64,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct SharedFeeLimitSet {
        pub limit_per_period: u128,
        pub period_secs: u64,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct AgentSpent {
        #[key]
        pub pubkey: felt252,
        pub token: ContractAddress,
        pub to: ContractAddress,
        pub amount: u256,
        /// Total the agent spent in the current window, this payment included.
        pub spent_in_period: u256,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct FeeCounted {
        #[key]
        pub pubkey: felt252,
        /// The most this transaction can be charged.
        pub max_fee: u256,
        /// Fees counted for the agent in the current window, this transaction included.
        pub fees_in_period: u128,
    }

    /// The transaction was valid but the account couldn't cover the transfers and the
    /// fee, so no transfer was made. The fee still counts against the budgets.
    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct PaymentSkipped {
        #[key]
        pub pubkey: felt252,
        pub needed: u256,
        pub balance: u256,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct OwnershipTransferStarted {
        #[key]
        pub previous_owner: ContractAddress,
        #[key]
        pub new_owner: ContractAddress,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct OwnershipTransferCancelled {
        #[key]
        pub owner: ContractAddress,
        pub cancelled: ContractAddress,
    }

    #[derive(Drop, PartialEq, Debug, starknet::Event)]
    pub struct OwnershipTransferred {
        #[key]
        pub previous_owner: ContractAddress,
        #[key]
        pub new_owner: ContractAddress,
    }

    /// What a transaction will use, worked out by `check_tx`.
    #[derive(Copy, Drop)]
    struct Charge {
        policy: AgentPolicy,
        total: u256,
        payments: u32,
        max_fee: u256,
    }

    /// `fee_token` is the token fees are paid in: STRK on Starknet.
    #[constructor]
    fn constructor(ref self: ContractState, owner: ContractAddress, fee_token: ContractAddress) {
        assert(owner.is_non_zero(), Errors::ZERO_ADDRESS);
        assert(fee_token.is_non_zero(), Errors::ZERO_ADDRESS);
        self.owner.write(owner);
        self.fee_token.write(fee_token);
        self.src5.register_interface(ISRC6_ID);
    }

    //
    // Protocol entry points
    //

    #[abi(embed_v0)]
    impl AccountImpl of IAccount<ContractState> {
        /// Accepts the transaction only if it is a v3 transaction signed by a registered agent
        /// key and it fits every limit. Read-only: no storage writes, no external calls.
        fn __validate__(self: @ContractState, calls: Array<Call>) -> felt252 {
            let tx_info = get_tx_info().unbox();
            assert(is_v3(tx_info.version), Errors::INVALID_TX_VERSION);
            let pubkey = self.verify_agent_signature(tx_info.transaction_hash, tx_info.signature);
            // Validation sees the block time rounded down to the hour.
            self
                .check_tx(
                    pubkey,
                    calls.span(),
                    get_block_timestamp(),
                    false,
                    policy::max_fee(tx_info.resource_bounds, tx_info.tip),
                    tx_info.tip,
                );
            starknet::VALIDATED
        }

        /// Repeats the checks with the exact clock, records what the transaction uses, then
        /// makes the transfers.
        fn __execute__(ref self: ContractState, calls: Array<Call>) {
            // Only the protocol may call this.
            assert(get_caller_address().is_zero(), Errors::INVALID_CALLER);
            let tx_info = get_tx_info().unbox();
            assert(is_v3(tx_info.version), Errors::INVALID_TX_VERSION);
            assert(tx_info.signature.len() == 3, Errors::INVALID_SIGNATURE);
            let pubkey = *tx_info.signature.at(0);

            let now = get_block_timestamp();
            let calls = calls.span();
            let max_fee = policy::max_fee(tx_info.resource_bounds, tx_info.tip);
            let charge = self.check_tx(pubkey, calls, now, true, max_fee, tx_info.tip);
            let token = charge.policy.token;

            // If the account can't cover the transfers and the fee, a transfer would fail,
            // the whole transaction would revert, and its fee would go unrecorded. Count the
            // fee and skip the transfers instead, so failing transactions still use up the
            // fee budgets.
            let balance = IERC20Dispatcher { contract_address: token }
                .balance_of(get_contract_address());
            let needed = if token == self.fee_token.read() {
                charge.total + max_fee
            } else {
                charge.total
            };
            if balance < needed {
                self.record(pubkey, charge, now, false);
                self.emit(PaymentSkipped { pubkey, needed, balance });
                return;
            }

            let spent_in_period = self.record(pubkey, charge, now, true);
            for call in calls {
                let (to, amount) = parse_transfer(call, token);
                self.emit(AgentSpent { pubkey, token, to, amount, spent_in_period });
            }
            for call in calls {
                let ret = execute_single_call(call);
                assert(ret.len() == 1 && *ret.at(0) == 1, Errors::TRANSFER_FAILED);
            }
        }

        /// Signatures are `[agent_pubkey, r, s]`. Valid only for an active agent key whose
        /// policy allows signing messages.
        fn is_valid_signature(
            self: @ContractState, hash: felt252, signature: Array<felt252>,
        ) -> felt252 {
            let signature = signature.span();
            if signature.len() != 3 {
                return 0;
            }
            let pubkey = *signature.at(0);
            let record = self.agents.read(pubkey);
            if !record.exists
                || record.revoked
                || self.paused.read()
                || !record.policy.can_sign_messages
                || policy::is_expired(record.policy.expires_at, get_block_timestamp()) {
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
            fee_token: ContractAddress,
        ) -> felt252 {
            core::panic_with_felt252(Errors::DEPLOY_ACCOUNT_REFUSED)
        }
    }

    //
    // Owner controls and views
    //

    #[abi(embed_v0)]
    impl AgentAccountImpl of IAgentAccount<ContractState> {
        /// A payment limit per token shared by every agent, so adding agents never adds up
        /// to more than this. Agents for a token can only be added once it is set.
        fn set_shared_limit(
            ref self: ContractState,
            token: ContractAddress,
            limit_per_period: u256,
            period_secs: u64,
        ) {
            self.assert_only_owner();
            assert(token.is_non_zero(), Errors::ZERO_ADDRESS);
            assert(limit_per_period > 0 && period_secs > 0, Errors::BAD_POLICY);
            let current = self.shared.read(token);
            self.shared.write(token, updated_shared(current, limit_per_period, period_secs));
            self.emit(SharedLimitSet { token, limit_per_period, period_secs });
        }

        /// A fee budget shared by every agent. Agents can only be added once it is set.
        fn set_shared_fee_limit(ref self: ContractState, limit_per_period: u128, period_secs: u64) {
            self.assert_only_owner();
            assert(limit_per_period > 0 && period_secs > 0, Errors::BAD_POLICY);
            let current = self.shared_fee.read();
            self.shared_fee.write(updated_shared(current, limit_per_period.into(), period_secs));
            self.emit(SharedFeeLimitSet { limit_per_period, period_secs });
        }

        fn add_agent(ref self: ContractState, pubkey: felt252, policy: AgentPolicy) {
            self.assert_only_owner();
            assert(pubkey != 0, Errors::BAD_POLICY);
            assert(!self.agents.read(pubkey).exists, Errors::AGENT_EXISTS);
            let now = get_block_timestamp();
            self.assert_valid_policy(policy, now);

            self.agents.write(pubkey, AgentRecord { policy, revoked: false, exists: true });
            self.usage.write(pubkey, Usage { period_start: now, spent: 0, payments: 0, fees: 0 });
            self.emit(AgentAdded { pubkey, policy });
        }

        /// Changes an agent's limits, expiry and permissions. The token can't change. Works
        /// on any agent, revoked included; it never un-revokes. What was already used in the
        /// current window still counts.
        fn set_policy(ref self: ContractState, pubkey: felt252, policy: AgentPolicy) {
            self.assert_only_owner();
            let mut record = self.agents.read(pubkey);
            assert(record.exists, Errors::UNKNOWN_AGENT);
            assert(policy.token == record.policy.token, Errors::TOKEN_IS_FIXED);
            self.assert_valid_policy(policy, get_block_timestamp());

            record.policy = policy;
            self.agents.write(pubkey, record);
            self.emit(PolicyChanged { pubkey, policy });
        }

        /// Allows or disallows a recipient. Only applies while the agent's policy has
        /// `restrict_recipients` set.
        fn set_recipient(
            ref self: ContractState, pubkey: felt252, recipient: ContractAddress, allowed: bool,
        ) {
            self.assert_only_owner();
            assert(self.agents.read(pubkey).exists, Errors::UNKNOWN_AGENT);
            assert(recipient.is_non_zero(), Errors::ZERO_ADDRESS);
            self.recipients.write((pubkey, recipient), allowed);
            self.emit(RecipientSet { pubkey, recipient, allowed });
        }

        /// Permanent. Takes effect on the agent's next transaction.
        fn revoke_agent(ref self: ContractState, pubkey: felt252) {
            self.assert_only_owner();
            let mut record = self.agents.read(pubkey);
            assert(record.exists, Errors::UNKNOWN_AGENT);
            assert(!record.revoked, Errors::ALREADY_REVOKED);
            record.revoked = true;
            self.agents.write(pubkey, record);
            self.emit(AgentRevoked { pubkey });
        }

        /// Stops or resumes every agent at once. Unlike revoke, it can be undone.
        fn set_paused(ref self: ContractState, paused: bool) {
            self.assert_only_owner();
            self.paused.write(paused);
            self.emit(PausedSet { paused });
        }

        /// The owner can move funds out at any time, whatever state the agents are in.
        fn withdraw(
            ref self: ContractState, token: ContractAddress, to: ContractAddress, amount: u256,
        ) {
            self.assert_only_owner();
            assert(to.is_non_zero(), Errors::ZERO_ADDRESS);
            let ok = IERC20Dispatcher { contract_address: token }.transfer(to, amount);
            assert(ok, Errors::TRANSFER_FAILED);
        }

        /// Step one of two: names the new owner. Nothing changes until they accept, so a
        /// mistyped address can't take the account. Calling again replaces the pending owner.
        fn transfer_ownership(ref self: ContractState, new_owner: ContractAddress) {
            self.assert_only_owner();
            let owner = self.owner.read();
            assert(
                new_owner.is_non_zero()
                    && new_owner != owner
                    && new_owner != get_contract_address(),
                Errors::BAD_NEW_OWNER,
            );
            self.pending_owner.write(new_owner);
            self.emit(OwnershipTransferStarted { previous_owner: owner, new_owner });
        }

        /// Step two: the pending owner takes over.
        fn accept_ownership(ref self: ContractState) {
            let pending = self.pending_owner.read();
            assert(pending.is_non_zero(), Errors::NO_PENDING_OWNER);
            assert(get_caller_address() == pending, Errors::NOT_PENDING_OWNER);
            let previous_owner = self.owner.read();
            self.owner.write(pending);
            self.pending_owner.write(Zero::zero());
            self.emit(OwnershipTransferred { previous_owner, new_owner: pending });
        }

        fn cancel_ownership_transfer(ref self: ContractState) {
            self.assert_only_owner();
            let pending = self.pending_owner.read();
            assert(pending.is_non_zero(), Errors::NO_PENDING_OWNER);
            self.pending_owner.write(Zero::zero());
            self.emit(OwnershipTransferCancelled { owner: self.owner.read(), cancelled: pending });
        }

        fn get_agent(self: @ContractState, pubkey: felt252) -> AgentInfo {
            let record = self.agents.read(pubkey);
            let usage = self.usage.read(pubkey);
            let now = get_block_timestamp();
            let period_secs = record.policy.period_secs;
            let current = policy::same_window(usage.period_start, period_secs, now);
            AgentInfo {
                policy: record.policy,
                status: self.status_of(record, now),
                period_start: policy::window_start(usage.period_start, period_secs, now),
                spent_this_period: if current {
                    usage.spent
                } else {
                    0
                },
                payments_this_period: if current {
                    usage.payments
                } else {
                    0
                },
                fees_this_period: if current {
                    usage.fees
                } else {
                    0
                },
            }
        }

        /// What the agent may still transfer right now: the smaller of its own period limit
        /// and the shared limit for its token. Zero unless the agent is active.
        fn remaining(self: @ContractState, pubkey: felt252) -> u256 {
            let record = self.agents.read(pubkey);
            let now = get_block_timestamp();
            if self.status_of(record, now) != AgentStatus::Active {
                return 0;
            }
            let p = record.policy;
            let usage = self.usage.read(pubkey);
            let own = policy::remaining(
                p.limit_per_period, usage.spent, usage.period_start, p.period_secs, now,
            );
            let s = self.shared.read(p.token);
            let shared = policy::remaining(
                s.limit_per_period, s.used, s.period_start, s.period_secs, now,
            );
            if own < shared {
                own
            } else {
                shared
            }
        }

        fn is_recipient_allowed(
            self: @ContractState, pubkey: felt252, recipient: ContractAddress,
        ) -> bool {
            self.recipients.read((pubkey, recipient))
        }

        fn get_shared_limit(self: @ContractState, token: ContractAddress) -> SharedLimitInfo {
            shared_info(self.shared.read(token), get_block_timestamp())
        }

        fn get_shared_fee_limit(self: @ContractState) -> SharedLimitInfo {
            shared_info(self.shared_fee.read(), get_block_timestamp())
        }

        fn is_paused(self: @ContractState) -> bool {
            self.paused.read()
        }

        fn owner(self: @ContractState) -> ContractAddress {
            self.owner.read()
        }

        fn pending_owner(self: @ContractState) -> ContractAddress {
            self.pending_owner.read()
        }

        fn fee_token(self: @ContractState) -> ContractAddress {
            self.fee_token.read()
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

        fn status_of(self: @ContractState, record: AgentRecord, now: u64) -> AgentStatus {
            if !record.exists {
                AgentStatus::Unknown
            } else if record.revoked {
                AgentStatus::Revoked
            } else if policy::is_expired(record.policy.expires_at, now) {
                AgentStatus::Expired
            } else if self.paused.read() {
                AgentStatus::Paused
            } else {
                AgentStatus::Active
            }
        }

        fn assert_valid_policy(self: @ContractState, p: AgentPolicy, now: u64) {
            assert(p.token.is_non_zero(), Errors::ZERO_ADDRESS);
            assert(p.limit_per_period > 0, Errors::BAD_POLICY);
            assert(
                p.max_per_payment > 0 && p.max_per_payment <= p.limit_per_period,
                Errors::BAD_POLICY,
            );
            assert(p.max_payments_per_period > 0, Errors::BAD_POLICY);
            assert(p.period_secs > 0, Errors::BAD_POLICY);
            assert(p.max_fee_per_tx > 0, Errors::BAD_POLICY);
            assert(p.fee_limit_per_period >= p.max_fee_per_tx, Errors::BAD_POLICY);
            assert(p.expires_at == 0 || p.expires_at > now, Errors::BAD_POLICY);
            assert(self.shared.read(p.token).limit_per_period > 0, Errors::NO_SHARED_LIMIT);
            assert(self.shared_fee.read().limit_per_period > 0, Errors::NO_SHARED_FEE_LIMIT);
        }

        /// Checks `[agent_pubkey, r, s]` against `hash` and returns the agent's key.
        fn verify_agent_signature(
            self: @ContractState, hash: felt252, signature: Span<felt252>,
        ) -> felt252 {
            assert(signature.len() == 3, Errors::INVALID_SIGNATURE);
            let pubkey = *signature.at(0);
            assert(self.agents.read(pubkey).exists, Errors::UNKNOWN_AGENT);
            assert(
                is_valid_stark_signature(hash, pubkey, signature.slice(1, 2)),
                Errors::INVALID_SIGNATURE,
            );
            pubkey
        }

        /// Panics unless the transaction fits every rule. `exact_clock` is false during
        /// validation, where `now` is rounded down to the hour; the checks then lean strict.
        fn check_tx(
            self: @ContractState,
            pubkey: felt252,
            calls: Span<Call>,
            now: u64,
            exact_clock: bool,
            max_fee: u256,
            tip: u128,
        ) -> Charge {
            assert(!self.paused.read(), Errors::PAUSED);
            let record = self.agents.read(pubkey);
            assert(record.exists, Errors::UNKNOWN_AGENT);
            assert(!record.revoked, Errors::AGENT_REVOKED);
            let p = record.policy;
            let expired = if exact_clock {
                policy::is_expired(p.expires_at, now)
            } else {
                policy::may_be_expired(p.expires_at, now)
            };
            assert(!expired, Errors::AGENT_EXPIRED);

            // Fees for this transaction.
            assert(tip <= p.max_tip, Errors::OVER_TIP_CAP);
            assert(max_fee <= p.max_fee_per_tx.into(), Errors::OVER_FEE_CAP);

            // Each transfer.
            assert(calls.len() > 0, Errors::NO_CALLS);
            let mut total: u256 = 0;
            let mut payments: u32 = 0;
            for call in calls {
                let (to, amount) = parse_transfer(call, p.token);
                assert(amount > 0, Errors::ZERO_AMOUNT);
                assert(amount <= p.max_per_payment, Errors::OVER_CAP);
                if p.restrict_recipients {
                    assert(self.recipients.read((pubkey, to)), Errors::RECIPIENT_NOT_ALLOWED);
                }
                total += amount;
                payments += 1;
            }

            // The agent's own period limits.
            let usage = self.usage.read(pubkey);
            let current = policy::same_window(usage.period_start, p.period_secs, now);
            let (spent, done, fees): (u256, u32, u128) = if current {
                (usage.spent, usage.payments, usage.fees)
            } else {
                (0, 0, 0)
            };
            let done: u256 = done.into();
            assert(
                done + payments.into() <= p.max_payments_per_period.into(),
                Errors::OVER_PAYMENT_COUNT,
            );
            assert(spent + total <= p.limit_per_period, Errors::OVER_LIMIT);
            let fees: u256 = fees.into();
            assert(fees + max_fee <= p.fee_limit_per_period.into(), Errors::OVER_FEE_BUDGET);

            // Limits shared by all agents.
            let s = self.shared.read(p.token);
            let used = policy::spent_in_window(s.used, s.period_start, s.period_secs, now);
            assert(used + total <= s.limit_per_period, Errors::OVER_SHARED_LIMIT);
            let f = self.shared_fee.read();
            let used = policy::spent_in_window(f.used, f.period_start, f.period_secs, now);
            assert(used + max_fee <= f.limit_per_period, Errors::OVER_SHARED_FEE_BUDGET);

            Charge { policy: p, total, payments, max_fee }
        }

        /// Records a checked transaction: always its payments count and fee, and its
        /// transfers only if they are going to be made. Returns the agent's spend in the
        /// current window.
        fn record(
            ref self: ContractState, pubkey: felt252, charge: Charge, now: u64, transfers: bool,
        ) -> u256 {
            let p = charge.policy;
            let total = if transfers {
                charge.total
            } else {
                0
            };
            // `check_tx` capped `max_fee` at `max_fee_per_tx`, a u128.
            let fee: u128 = charge.max_fee.try_into().unwrap();

            let usage = self.usage.read(pubkey);
            let current = policy::same_window(usage.period_start, p.period_secs, now);
            let updated = if current {
                Usage {
                    period_start: usage.period_start,
                    spent: usage.spent + total,
                    payments: usage.payments + charge.payments,
                    fees: usage.fees + fee,
                }
            } else {
                Usage {
                    period_start: policy::window_start(usage.period_start, p.period_secs, now),
                    spent: total,
                    payments: charge.payments,
                    fees: fee,
                }
            };
            self.usage.write(pubkey, updated);
            self.emit(FeeCounted { pubkey, max_fee: charge.max_fee, fees_in_period: updated.fees });

            let s = self.shared.read(p.token);
            self.shared.write(p.token, used_more(s, total, now));
            let f = self.shared_fee.read();
            self.shared_fee.write(used_more(f, charge.max_fee, now));
            updated.spent
        }
    }

    /// The one call an agent may make: `transfer(recipient, amount)` on its own token.
    /// Anything else (`approve`, `transfer_from`, another token, another contract, extra
    /// calldata, the zero address) is refused.
    fn parse_transfer(call: @Call, token: ContractAddress) -> (ContractAddress, u256) {
        let Call { to, selector, calldata } = *call;
        assert(to == token, Errors::CALL_NOT_ALLOWED);
        assert(selector == selector!("transfer"), Errors::CALL_NOT_ALLOWED);
        assert(calldata.len() == 3, Errors::CALL_NOT_ALLOWED);
        let mut data = calldata;
        let recipient: ContractAddress = Serde::deserialize(ref data)
            .expect(Errors::CALL_NOT_ALLOWED);
        let amount: u256 = Serde::deserialize(ref data).expect(Errors::CALL_NOT_ALLOWED);
        assert(recipient.is_non_zero(), Errors::CALL_NOT_ALLOWED);
        (recipient, amount)
    }

    /// v3 transactions only, or their fee-estimation (query) form. Older versions carry no
    /// resource bounds, so the fee caps couldn't see what they may charge.
    fn is_v3(version: felt252) -> bool {
        let query_v3: felt252 = (QUERY_OFFSET + 3).try_into().unwrap();
        version == 3 || version == query_v3
    }

    fn updated_shared(current: Shared, limit_per_period: u256, period_secs: u64) -> Shared {
        if current.limit_per_period == 0 {
            // First time: the first window starts now.
            Shared { limit_per_period, period_secs, period_start: get_block_timestamp(), used: 0 }
        } else {
            Shared { limit_per_period, period_secs, ..current }
        }
    }

    fn used_more(s: Shared, amount: u256, now: u64) -> Shared {
        let update = policy::apply_spend(s.used, s.period_start, s.period_secs, now, amount);
        Shared { period_start: update.period_start, used: update.spent, ..s }
    }

    fn shared_info(s: Shared, now: u64) -> SharedLimitInfo {
        SharedLimitInfo {
            limit_per_period: s.limit_per_period,
            period_secs: s.period_secs,
            period_start: policy::window_start(s.period_start, s.period_secs, now),
            used_this_period: policy::spent_in_window(s.used, s.period_start, s.period_secs, now),
        }
    }
}
