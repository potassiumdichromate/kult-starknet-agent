# KULT agent account on Starknet

[![CI](https://github.com/potassiumdichromate/kult-starknet-agent/actions/workflows/ci.yml/badge.svg)](https://github.com/potassiumdichromate/kult-starknet-agent/actions/workflows/ci.yml)

An account contract for AI agents. The account holds the agent's funds. The owner, who is the player's own Starknet wallet, sets what each agent key may do:

- which token it may send, and to whom;
- how much per payment, per day, and how many payments a day;
- how much it may spend on fees per transaction and per day, and how large a tip it may set;
- when the key expires.

The owner can also pause every agent at once or revoke a key for good.

Starknet has native account abstraction: every account is a contract, and the protocol asks the account itself whether to accept a transaction. These rules live in the account's `__validate__` and `__execute__`, so the network enforces them, not KULT's backend. A leaked or misbehaving agent key can do no more than its policy allows.

It's the first piece of KULT's agent-to-agent commerce on Starknet. On Base, each KULT agent has its own wallet owned by the player's wallet, but the agent's wallet is a plain key and the limits sit in our backend. Here the limits are part of the account.

| | KULT on Base today | This account on Starknet |
|---|---|---|
| Agent's wallet | An EOA, a plain key | This contract |
| Player's control | The player's wallet owns the agent record | The player's wallet is the account's `owner` |
| Spending limits | Enforced by the KULT backend | Enforced by the account in `__validate__` and `__execute__` |
| Fees | Unlimited: the key pays whatever it signs | Capped per transaction, per day per agent, and per day across all agents |
| Revoke | Backend flag | `revoke_agent` from the player's wallet, effective on the next transaction |

## Live on Starknet Sepolia

Run of 12 December 2026 (v2 contract). The full terminal output of this run is in [`docs/sepolia-run.txt`](docs/sepolia-run.txt).

| | |
|---|---|
| Class hash | [`0xf8e6f959…1272`](https://sepolia.voyager.online/class/0xf8e6f95907332333e7d970894903d8e13562cbaffc167526def38495ef1272) ([declare tx](https://sepolia.voyager.online/tx/0x6d2f065b46764d884f9d2e07a23ee4815e1115b20b8b58f01875ea71c5560d3), 10 December 2026). `scarb build` of this commit produces the same hash. |
| Agent account | [`0x04b78e5a…6507`](https://sepolia.voyager.online/contract/0x04b78e5aea635a7580342a46f222019fe6fc450a8455769d31cc6ac99e286507) |
| Owner wallet (demo) | [`0x05752652…f2b39`](https://sepolia.voyager.online/contract/0x05752652780fd13c515d31395f19cb63e2be9d90d376d266a5a44b80ab2f2b39), an OpenZeppelin account standing in for the player's Argent or Braavos wallet |
| Merchant | [`0x0787e675…8ef8`](https://sepolia.voyager.online/contract/0x0787e675f2c6e75252787d063b52070214a02e26e7a6fa066f759046d00d8ef8), a separate address from the owner wallet (an agent account from an earlier run, so the test STRK can be recovered) |
| Agent key `kult-agent-1` | `0x725622f431af14ddb2f96fa3db7a22ffb31c0c981c8d8d219cdce8cd3c9dec7` |
| Agent policy | STRK only. 4 STRK per payment, 10 STRK and 5 payments per 24 hours. Fees at most 1 STRK per transaction and 3 STRK per day, tip at most 10⁹ FRI per unit of L2 gas. Allow-listed recipients only (the merchant). No expiry. |
| Shared limits | 20 STRK and 5 STRK of fees per 24 hours, across all agents |

| # | What happened | Result | Block | Evidence |
|---|---|---|---|---|
| 1 | Owner deploys the agent account | Deployed | 19525513 | [tx](https://sepolia.voyager.online/tx/0x10b36f49309efa3377c3dac104c9398f469bff9d6c02ca642bc225e0a41de5a) |
| 1 | Owner funds it with 12 STRK, sets the shared limits, adds `kult-agent-1`, allow-lists the merchant (one multicall) | Succeeded | 19525522 | [tx](https://sepolia.voyager.online/tx/0x3e22dd9b286c67ce7a284e0fb8fd9bd621f3bc82dcd65f93f66302fdcd0b68f) |
| 2 | Agent pays 3 STRK | **Succeeded**, 7 STRK left today | 19525528 | [tx](https://sepolia.voyager.online/tx/0x4fe5a9252d5f27d84a74348a20cc30681301ba2df7237955c9b600abca68e06) |
| 3 | Agent tries 5 STRK in one payment | **Blocked**: per-payment limit | none | RPC: `starknet_addInvokeTransaction` → error 55 "Account validation failed": `'over per-payment cap'` |
| 4 | Agent pays 4 STRK | **Succeeded**, 3 STRK left today | 19525533 | [tx](https://sepolia.voyager.online/tx/0x4bf2a2281249d41acb4f2f6a908eaa604fe1148f8c963850c7e599cbef0b627) |
| 5 | Agent tries 4 STRK more: under the cap, over the day | **Blocked**: cumulative limit | none | RPC: error 55: `'over period limit'` |
| 6 | Agent tries 1 STRK to an address the owner never allowed | **Blocked**: recipient allow-list | none | RPC: error 55: `'recipient not allowed'` |
| 7 | Agent tries 1 STRK with fee bounds of 1.5 STRK | **Blocked**: fee cap | none | RPC: error 55: `'over fee cap'` |
| 8 | Owner revokes the agent | Succeeded | 19525543 | [tx](https://sepolia.voyager.online/tx/0x4d9f7675c4ccd721611c5ae615fee069b5f04d0df9ec85e2a6ffb0fba7491cc) |
| 9 | Agent tries 1 STRK, within every limit | **Blocked**: post-revocation | none | RPC: error 55: `'agent revoked'` |

The run sent five transactions (deploy, setup, two payments, revoke); with the class declaration from 10 December that makes six transaction links above. All six were re-checked through a second RPC (publicnode): every receipt is `SUCCEEDED`, and each Voyager page shows "Transaction Executed". The two agent payments cost 0.171 and 0.126 STRK in fees. After the run, the agent account's nonce is 2 (the two payments) and its balance is 4.7032 STRK, which shows that none of the five blocked attempts reached the chain or cost a fee. The script checks this after every blocked attempt: same nonce, same balance. Full addresses, block numbers, the policy and each step's result or RPC error are in [`demo/deployments/sepolia.json`](demo/deployments/sepolia.json).

The payment-count cap (`max_payments_per_period`) and the tip cap (`max_tip`) are covered by the tests, not shown in the live run.

### Why the blocked payments have no explorer link

A Starknet account checks a transaction in two steps:

- `__validate__` runs before the transaction is accepted. If it fails, the transaction never goes on-chain and nobody pays a fee.
- `__execute__` runs the calls. If it fails, a reverted transaction lands on-chain and the account still pays the fee.

This account refuses rule-breaking payments in `__validate__`. So the evidence for a blocked payment is the node's answer to `starknet_addInvokeTransaction`: error 55, "Account validation failed", carrying the account's own reason string. There is nothing on-chain to link to. The alternative, letting the payments revert on-chain, would give each attempt a link, but a misbehaving agent could then spend the owner's STRK on fees.

## How it works

### Roles

| Role | What it is | Can do |
|---|---|---|
| Owner | The player's wallet address | Set shared limits, add agents, change policies, allow-list recipients, pause, revoke, withdraw, transfer ownership. No limits. |
| Agent | A Stark key held by the KULT agent service | Send its token within its policy, until revoked, expired or paused |
| Agent account | This contract | Accepts transactions signed by an active agent key only |

Owner actions are ordinary calls from the owner's wallet, checked with `get_caller_address() == owner`. The owner never signs for the account itself, so a player can revoke from Argent or Braavos like any other contract call.

Agents sign with Stark keys. The signature is `[agent_pubkey, r, s]`: the key comes first so the account knows which policy applies.

### The policy

Each agent key has an `AgentPolicy`:

| Field | Meaning |
|---|---|
| `token` | The one token the agent may transfer. Fixed for the life of the key. |
| `max_per_payment` | Cap on each transfer |
| `limit_per_period`, `period_secs` | Cap on the sum of transfers in one period |
| `max_payments_per_period` | Cap on the number of transfers in one period |
| `max_fee_per_tx` | Cap on the most one transaction can be charged, tip included (FRI) |
| `max_tip` | Cap on the tip per unit of L2 gas |
| `fee_limit_per_period` | Cap on the fees counted in one period |
| `expires_at` | When the key stops working; 0 means never |
| `restrict_recipients` | If true, the agent may pay only recipients the owner allow-listed for it |
| `can_sign_messages` | If true, `is_valid_signature` accepts the agent's signatures on off-chain messages. Off by default. |

On top of the per-agent policies, two limits are shared by every agent on the account: a payment limit per token and a fee budget, both per period. Agents can only be added once both are set. However many agent keys exist, or leak, the account can't lose more than the shared limits in a period.

### The checks

An agent may only call `transfer(recipient, amount)` on its own token. `approve`, `increase_allowance`, `transfer_from`, other tokens, other contracts, the account's own functions, extra calldata and the zero address are refused, because each of them would get around the limits. A multicall passes only if every call in it passes, and each transfer in it counts as a payment.

| Check | `__validate__` | `__execute__` |
|---|---|---|
| v3 transaction (or its fee-estimation form) | ✓ | ✓ |
| Signature by a registered agent key | ✓ | |
| Agents not paused; key not revoked | ✓ | ✓ |
| Key not expired | ✓ (hour-rounded clock, strict) | ✓ (exact clock) |
| Tip ≤ `max_tip`; maximum fee ≤ `max_fee_per_tx` | ✓ | ✓ |
| Only `transfer` on the agent's token, non-zero amount, non-zero recipient | ✓ | ✓ |
| Amount ≤ `max_per_payment` | ✓ | ✓ |
| Recipient allow-listed, if restricted | ✓ | ✓ |
| Payments, amount and fees within the agent's period limits | ✓ (read-only) | ✓ (exact, then recorded) |
| Amount and fees within the shared limits | ✓ (read-only) | ✓ (exact, then recorded) |

A transaction's maximum fee is worked out from its own resource bounds: the sum of `max_amount × max_price_per_unit` over L1 gas, L2 gas and L1 data, plus `tip × L2 gas max_amount`. The protocol never charges more than that, so the account caps it and counts it against the fee budgets. Older transaction versions (v0–v2) carry no resource bounds, so they are refused.

`__validate__` reads storage but makes no external calls and no writes. During validation the protocol rounds the block time down to the hour, so the account leans strict there: it treats a key as expired from the hour before its expiry, and near a period rollover it still counts the old period's usage. Rounding can make validation stricter than execution, never looser.

`__execute__` repeats every check with the exact clock and records what the transaction uses. It then checks the account's balance before transferring. A transfer bigger than the balance would pass validation, because validation can't read balances, and then revert, leaving its fee unrecorded. So when the balance can't cover the transfers (plus the maximum fee, if the agent pays in STRK), the account records the fee and the payment, makes no transfer, and emits `PaymentSkipped`. Failing payments therefore still use up the fee budget, and an agent can't drain the account on fees by sending payments that are bound to fail.

Spending windows are aligned to the agent's start time: with a 24-hour period that started at 09:00, the limits reset at 09:00 every day, however long the agent sat idle.

### Ownership and other owner controls

- **Two-step ownership transfer.** `transfer_ownership(new)` only names a pending owner. Nothing changes until that address calls `accept_ownership()`, so a mistyped address can't take the account. The owner can replace or `cancel_ownership_transfer()` at any time. Zero, the current owner and the account itself are refused as new owners. The last would lock the account, since it can only make agent transfers.
- **Pause.** `set_paused(true)` stops every agent at once, and unlike revoke it can be undone.
- **Revoke** is permanent. A revoked key can't be added back, so give the agent a new key.
- **Withdraw.** The owner can always withdraw, whatever state the agents are in.
- **Message signatures.** `is_valid_signature` accepts an agent's signature only if its policy has `can_sign_messages`, and the key is active and the account not paused. It's off by default: a signature accepted there could authorise actions in other protocols, such as a Permit-style approval or an off-chain order, that this account's limits never see.

There is no upgrade function, so the rules can't be changed under an agent. The account refuses `declare` and `deploy_account` transactions: the owner deploys it through the Universal Deployer, paying the deploy fee from the owner's own wallet.

### Contract surface

- **Protocol:** `__validate__`, `__execute__`, `is_valid_signature`, `__validate_declare__` and `__validate_deploy__` (both refuse), `supports_interface` (SRC6, SRC5).
- **Owner only:**
  - `set_shared_limit(token, limit, period_secs)`, `set_shared_fee_limit(limit, period_secs)`;
  - `add_agent(pubkey, policy)`, `set_policy(pubkey, policy)`, `set_recipient(pubkey, recipient, allowed)`, `revoke_agent(pubkey)`;
  - `set_paused(paused)`, `withdraw(token, to, amount)`;
  - `transfer_ownership(new_owner)`, `cancel_ownership_transfer()`.
- **Pending owner:** `accept_ownership()`.
- **Views:**
  - `get_agent(pubkey)` returns the policy, the status (`Unknown | Active | Revoked | Expired | Paused`), the window start, and the spend, payments and fees used in this window;
  - `remaining(pubkey)` is the smaller of the agent's own and the shared limit;
  - `is_recipient_allowed`, `get_shared_limit(token)`, `get_shared_fee_limit()`, `is_paused`, `owner`, `pending_owner`, `fee_token`.
- **Events:** `AgentAdded`, `PolicyChanged`, `RecipientSet`, `AgentRevoked`, `PausedSet`, `SharedLimitSet`, `SharedFeeLimitSet`, `AgentSpent`, `FeeCounted`, `PaymentSkipped`, `OwnershipTransferStarted`, `OwnershipTransferCancelled`, `OwnershipTransferred`.

The account uses OpenZeppelin Cairo Contracts v4.0.1 for SRC5, the Stark signature check and call execution. The validation logic is this repo's own, because OpenZeppelin's `AccountComponent` validates a single owner key.

## Repo layout

```
Scarb.toml, .tool-versions      Cairo package and pinned toolchain
src/agent_account.cairo         the account
src/policy.cairo                limit, period, expiry and fee maths, pure functions
src/interface.cairo             interfaces, AgentPolicy, AgentInfo, error strings
src/mocks.cairo                 test-only ERC20 (compiled for tests only)
tests/                          snforge tests: 102, including fuzz tests
demo/                           TypeScript + starknet.js: owner wallet setup and the demo
demo/deployments/sepolia.json   addresses, transactions and RPC errors from the Sepolia run
.github/workflows/ci.yml        format, build, tests, demo typecheck, end-to-end demo on devnet
docs/RECORDING_SCRIPT.md        60–90 second demo script
.env.example                    RPC and owner key variables; the real .env is git-ignored
```

## Build and test

Starknet's tools don't run on native Windows, so on Windows use WSL (Ubuntu 24.04 here). Install the toolchain with [starkup](https://github.com/software-mansion/starkup), then match `.tool-versions`:

| Tool | Version |
|---|---|
| Scarb (Cairo) | 2.22.0 |
| Starknet Foundry (snforge, sncast) | 0.65.0 |
| starknet-devnet | 0.12.0 |
| OpenZeppelin Cairo Contracts | 4.0.1 |
| starknet.js (demo) | 10.8.0 |

```sh
scarb fmt --check
scarb build
snforge test
```

Result on 12 December 2026: `Tests: 102 passed, 0 failed, 0 ignored, 0 filtered out`. The fuzz tests run 64 cases each by default; CI runs them with `--fuzzer-runs 256`.

Cairo 2.22 compiles to Sierra 1.10.0. As of December 2026, Starknet Sepolia (v0.14.4) accepts Sierra 1.10.0 only, so older compilers won't declare there.

### CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push and pull request:

1. `scarb fmt --check`, `scarb build`, `snforge test --fuzzer-runs 256`;
2. the demo's TypeScript typecheck;
3. the whole demo end to end against `starknet-devnet` 0.12.0: declare, deploy, three payments, five blocked attempts, revoke.

### What the tests cover

| Area | Tests |
|---|---|
| Within the limits: goes through, spend recorded, event emitted | `test_payments` |
| Per-payment cap, in one payment and inside a multicall | `test_payments`, `test_limits` |
| Period limit, in one payment and across several; rollover; aligned windows | `test_limits`, `test_policy` |
| Payments per period, multicalls counted per transfer | `test_aggregate` |
| Shared limits across agent keys: payments and fees, ten keys can't exceed one limit | `test_aggregate`, `test_fees` |
| Fee cap, tip cap, every resource counted, the tip counted toward the cap | `test_fees` |
| Cumulative fee budget per period; rejected transactions use none of it | `test_fees` |
| Fee drain through payments bound to fail: fee recorded, transfer skipped | `test_fees` |
| Zero-value transfers; recipient allow-lists, per agent, alone and in multicalls | `test_recipients` |
| Pause and unpause | `test_aggregate` |
| Revoked, and reflected immediately | `test_revoke` |
| Expired, including the strict last hour in validation | `test_expiry`, `test_policy` |
| `approve`, `increase_allowance`, `transfer_from`, another token, another contract, the account itself, extra calldata, the zero address | `test_calls` |
| Wrong signature, unknown key, forged key prefix, missing prefix, extra elements | `test_signatures`, `test_adversarial` |
| Message signatures off by default, and switched on and off | `test_signatures`, `test_revoke` |
| Two-step ownership: pending owner powerless, only they can accept, cancel, replace, bad targets, old owner locked out | `test_ownership` |
| Owner functions refused for anyone else, the account itself included | `test_access` |
| Pre-v3 transactions refused; v3 fee estimation allowed | `test_adversarial` |
| Overflow attempts: the largest amount, the largest fee bounds | `test_adversarial` |
| Splitting a payment to dodge the cap; spending across a rollover | `test_adversarial` |
| Fuzz: random payment sequences match a model of the policy, and never pay out more than the limit | `test_adversarial` |
| Fuzz: random fee bounds and tips are accepted exactly when within the caps | `test_adversarial` |
| Fuzz: random keys never get a payment through | `test_adversarial` |
| Only the protocol can call `__execute__`; SRC5; declare and deploy-account refused | `test_protocol` |

Policy refusals are tested twice. A transaction run the way the protocol runs it (validate, then execute) must be refused at validation. Calling `__execute__` directly must refuse it too.

## Run the demo

Build first (`scarb build`): the demo declares the class from `target/dev`.

```sh
cd demo
npm install
```

**Devnet.** In WSL, start `starknet-devnet --seed 0 --host 0.0.0.0 --port 5050`, then:

```sh
npm run demo
```

The owner is devnet's predeployed account #0.

**Sepolia.**

```sh
npm run new-owner      # creates an owner key in ../.env (never printed) and shows the address
# fund that address with STRK from https://starknet-faucet.vercel.app
npm run deploy-owner   # deploys the owner wallet
npm run demo:sepolia   # declares if needed, deploys a fresh agent account, runs the nine steps
```

Each run deploys a new agent account with a new agent key, because a revoke is permanent. Once the class is declared, a run costs about 0.7 STRK in fees. The v2 declare cost 26 STRK. The 12 STRK the owner moves in stays in that run's agent account, minus what the agent spent, and the owner can take it back with `withdraw`.

The default Sepolia RPC is `https://starknet-sepolia.drpc.org`. Set `SEPOLIA_RPC_URL` in `.env` to use another; its node must be able to compile Sierra 1.10 to estimate the declare fee.

## Notes for integrators

- **Fee estimates must be signed.** `__execute__` reads the agent key from the signature, so an estimate with `SKIP_VALIDATE` and an empty signature fails with `invalid signature`. Estimate agent transactions with validation on; in starknet.js, pass `{ skipValidate: false }`. See `demo/src/agent-signer.ts` for the `[pubkey, r, s]` signer.
- **Set the tip yourself.** An automatic tip estimate can exceed the agent's `max_tip` or push the maximum fee over `max_fee_per_tx`. The demo sends `tip: 0`.
- **Size the fee cap from real bounds.** starknet.js adds a margin to its estimates. On Sepolia in December 2026 a payment's bounds came to about 0.34 STRK, against an actual fee of 0.11–0.15 STRK.
- **Revocation takes effect on the agent's next transaction.** `__execute__` re-checks it too, so no path around validation can spend after a revoke.

## Known limitations

- **Fees are counted at their maximum.** The account can't see the final fee, so each transaction counts its maximum fee (from its bounds and tip) against the budgets. Budgets run out sooner than the fees actually paid; size them for that.
- **One fixed window per period.** An agent can spend a full period's limit just before a rollover and again just after it: up to 2 × the limit in a short span. A sliding window would close that, at the cost of more storage per payment.
- **Fees paid in a token other than the agent's.** If the agent's token isn't STRK, the balance check before transfers covers the token only. The fee itself is still capped and budgeted.
- **A transfer can still revert for reasons the account can't see** (a paused or broken token, say). Its fee goes unrecorded, but it is still capped by `max_fee_per_tx`, and such failures can't be triggered by the agent's choice of amount.
- **Validation clock.** Validation sees the block time rounded down to the hour, so near an expiry or a rollover it is stricter than execution, never looser. An agent may be refused for up to an hour early.
- **Not covered here:** SNIP-9 outside execution, paymasters and session keys. Only the owner can approve recipients; there's no per-recipient limit.
- **No audit.** Testnet only; not for mainnet funds.
- **Demo keys.** The demo owner wallet's signing key was rotated on 12 December 2026 ([`set_public_key` tx](https://sepolia.voyager.online/tx/0x4a002ce843a61bd6540ed91523fdef197cc9ed0bb8113bb493541f90c6a3a2a)) before the run above; the old key no longer signs for it. No private key is in this repository or its history; `.env` is git-ignored. The agent key is generated fresh for each run and never stored.

Good next steps: an external audit, Sepolia USDC as a second token, paymaster support, and a "Revoke agent" button in Kult World that calls `revoke_agent` from the player's wallet.
