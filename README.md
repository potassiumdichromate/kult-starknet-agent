# KULT agent account on Starknet

An account contract for AI agents. The account holds the agent's funds, and the owner (the player's own Starknet wallet) sets what the agent may spend: one allow-listed token, a cap per payment, a limit per period, an expiry, and a revoke switch. The rules live in the account itself, so the chain enforces them, not KULT's backend.

It's the first piece of KULT's agent-to-agent commerce on Starknet. On Base, each KULT agent has its own wallet owned by the player's wallet, but the agent's wallet is a plain key and the limits sit in our backend. Here the limits are part of the account.

| | KULT on Base today | This account on Starknet |
|---|---|---|
| Agent's wallet | An EOA, a plain key | This contract |
| Player's control | The player's wallet owns the agent record | The player's wallet is the account's `owner` |
| Spending limits | Enforced by the KULT backend | Enforced by the account in `__validate__` and `__execute__` |
| Revoke | Backend flag | `revoke_agent` from the player's wallet, effective on the next transaction |

## Live on Starknet Sepolia

| | |
|---|---|
| Class hash | [`0x485088e3…4c328`](https://sepolia.voyager.online/class/0x485088e3ad0619ba049842889601e43e7a9e5340f706c1e0fb797686394c328) ([declare tx](https://sepolia.voyager.online/tx/0xa2aa23b08ff7ef99bdc73aad2bfe8468f287f7878869c34b2e0bcfb217e67b)) |
| Agent account | [`0x0706f80e…66739`](https://sepolia.voyager.online/contract/0x0706f80e92f74286221801ed71403007b03f8bfed9493d6e6f0987870d366739) |
| Owner wallet (demo) | [`0x05752652…f2b39`](https://sepolia.voyager.online/contract/0x05752652780fd13c515d31395f19cb63e2be9d90d376d266a5a44b80ab2f2b39), an OpenZeppelin account standing in for the player's Argent or Braavos wallet |
| Agent key `kult-agent-1` | `0x11f11005c62f689e6135b38241160f8969798fcdb5c8256ea53181fd12fd6a8` |
| Policy | STRK only, 10 STRK per 24 hours, 4 STRK cap per payment |

The demo run of 10 December 2026:

| # | What happened | Result | On-chain |
|---|---|---|---|
| 1 | Owner deploys the agent account | Deployed | [tx](https://sepolia.voyager.online/tx/0x3a42ac4942bb107ea580906c4782b9a50bec4db41661516cea9f8d9d7c5f61f) |
| 1 | Owner funds it with 6 STRK and adds `kult-agent-1` | Succeeded | [tx](https://sepolia.voyager.online/tx/0x1cd139937a644a850d06d5effcfe3c25ce886f0493aa0628d033ab4818c310e) |
| 2 | Agent pays 3 STRK | **Succeeded**, 7 STRK left today | [tx](https://sepolia.voyager.online/tx/0x42fee9b8a8888aec5961ae89015c43c5866a4eb8d1b9d06a217d64c22a99721) |
| 3 | Agent tries 5 STRK | **Blocked**: `over per-payment cap` | None: refused before the chain, no fee |
| 4 | Owner revokes the agent | Succeeded | [tx](https://sepolia.voyager.online/tx/0x6b3a5e2aa240042678a4be0cb828cca277a60777993f5401dfdc1db6abae8f9) |
| 5 | Agent tries 1 STRK, within its limits | **Blocked**: `agent revoked` | None: refused before the chain, no fee |

For both blocked payments the node answered `starknet_addInvokeTransaction` with error 55, "Account validation failed", carrying the account's reason. The script then checks that the agent account's nonce and STRK balance did not change.

## Why the blocked payments have no explorer link

A Starknet account checks a transaction in two steps:

- `__validate__` runs before the transaction is accepted. If it fails, the transaction never goes on-chain and nobody pays a fee.
- `__execute__` runs the calls. If it fails, a reverted transaction lands on-chain and the account still pays the fee.

This account refuses rule-breaking payments in `__validate__`. A revoked or over-limit agent therefore can't burn the owner's funds on fees by sending transactions that would only fail later. The cost is that there is nothing to link to: the transaction never existed on-chain. The alternative, letting them revert on-chain, gives each attempt a link but lets a misbehaving agent spend the owner's STRK on fees.

## How it works

### Roles

| Role | What it is | Can do |
|---|---|---|
| Owner | The player's wallet address | Add agents, change limits, revoke, withdraw, transfer ownership. No limits. |
| Agent | A Stark key held by the KULT agent service | Send its allow-listed token within its limits, until revoked or expired |
| Agent account | This contract | Accepts transactions signed by an active agent key only |

Owner actions are ordinary calls from the owner's wallet, checked with `get_caller_address() == owner`. The owner never signs for the account itself, so a player can revoke from Argent or Braavos like any other contract call.

Agents sign with Stark keys. The signature is `[agent_pubkey, r, s]`: the key comes first so the account knows which policy applies.

### Rules

An agent may only call `transfer(recipient, amount)` on its allow-listed token. `approve`, `increase_allowance`, `transfer_from`, other tokens, other contracts and the account's own functions are refused, because an approval would get around the limit. A multicall passes only if every call in it passes. Each transfer must be within the per-payment cap, and the sum must fit in what's left of the period limit.

| Check | `__validate__` | `__execute__` |
|---|---|---|
| Signature by a registered agent key | ✓ | |
| Not revoked | ✓ | ✓ |
| Not expired | ✓ (hour-rounded clock, strict) | ✓ (exact clock) |
| Only `transfer` on the allow-listed token | ✓ | ✓ |
| Cap per payment | ✓ | ✓ |
| Limit per period | ✓ (read-only) | ✓ (exact, then records the spend) |

`__validate__` reads storage but makes no external calls and no writes. During validation the protocol rounds the block time down to the hour, so the account leans strict: it treats a key as expired from the hour before its expiry, and near a period rollover it still counts the old period's spending. Rounding can make validation stricter than execution, never looser. `__execute__` repeats every check with the exact clock, records the spend, emits `AgentSpent` for each transfer, then makes the transfers.

Spending windows are aligned to the agent's start time: with a 24-hour period that started at 09:00, the limit resets at 09:00 every day, however long the agent sat idle.

There is no upgrade function, so the rules can't be changed under an agent. The account refuses `declare` and `deploy_account` transactions: the owner deploys it through the Universal Deployer, paying the deploy fee from the owner's own wallet.

### Contract surface

- Protocol: `__validate__`, `__execute__`, `is_valid_signature` (valid only for an active agent key), `__validate_declare__` and `__validate_deploy__` (both refuse), `supports_interface` (SRC6, SRC5).
- Owner only: `add_agent(pubkey, token, limit_per_period, period_secs, max_per_tx, expires_at)`, `set_limits(pubkey, limit_per_period, period_secs, max_per_tx, expires_at)`, `revoke_agent(pubkey)`, `withdraw(token, to, amount)`, `transfer_ownership(new_owner)`.
- Views: `get_agent(pubkey)` (policy, spent this period, period start, status `Unknown | Active | Revoked | Expired`), `remaining(pubkey)`, `owner()`.
- Events: `AgentAdded`, `LimitsChanged`, `AgentRevoked`, `AgentSpent`, `OwnershipTransferred`.

`expires_at = 0` means the key never expires. Revoke is permanent; a revoked key can't be added back, so give the agent a new key. `set_limits` works on any agent, revoked or expired included, but never un-revokes. The owner can always withdraw, whatever state the agents are in.

The account uses OpenZeppelin Cairo Contracts v4.0.1 for SRC5, the Stark signature check, the transaction version check and call execution. The validation logic is this repo's own, because OpenZeppelin's `AccountComponent` validates a single owner key.

## Repo layout

```
Scarb.toml, .tool-versions      Cairo package and pinned toolchain
src/agent_account.cairo         the account
src/policy.cairo                limit, period and expiry maths, pure functions
src/interface.cairo             interfaces, AgentInfo, error strings
src/mocks.cairo                 test-only ERC20 (compiled for tests only)
tests/                          snforge tests, 62 of them
demo/                           TypeScript + starknet.js: owner wallet setup and the three-payment demo
demo/deployments/sepolia.json   addresses and transaction hashes from the Sepolia run
docs/RECORDING_SCRIPT.md        60–90 second screen recording script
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
scarb build
snforge test      # 62 tests
```

Cairo 2.22 compiles to Sierra 1.10.0. As of December 2026, Starknet Sepolia (v0.14.4) accepts Sierra 1.10.0 only, so older compilers won't declare there.

### What the tests cover

| Plan item | Tests |
|---|---|
| Within the limit: goes through, spend recorded, event emitted | `test_payments` |
| Over the cap per payment: rejected | `test_payments`, `test_limits` |
| Over the period limit, in one payment and across several | `test_limits` |
| Period rollover: the agent can spend again | `test_limits`, `test_policy` |
| Revoked: rejected, and reflected immediately | `test_revoke` |
| Expired: rejected, including the strict last hour in validation | `test_expiry`, `test_policy` |
| `approve`, `increase_allowance`, `transfer_from`, another token, another contract, the account itself | `test_calls` |
| A multicall that sums over the limit | `test_limits` |
| Wrong signature, unknown key, forged key prefix, missing prefix | `test_signatures` |
| Owner functions called by anyone else, the account itself included | `test_access` |
| Owner can withdraw and change limits whatever the agent state | `test_access` |
| Only the protocol can call `__execute__`; SRC5; declare and deploy-account refused | `test_protocol` |

Policy refusals are tested twice: a transaction run the way the protocol runs it (validate, then execute) must be refused at validation, and calling `__execute__` directly must refuse it too.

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
npm run demo:sepolia   # declares if needed, deploys a fresh agent account, runs the five steps
```

Each run deploys a new agent account with a new agent key, because a revoke is permanent. A run costs about 0.3 STRK in fees once the class is declared. The declare itself cost about 14 STRK. The 6 STRK the owner moves in stays in that run's agent account, minus what the agent spent, and the owner can take it back with `withdraw`.

The default Sepolia RPC is `https://starknet-sepolia.drpc.org`. Set `SEPOLIA_RPC_URL` in `.env` to use another; its node must be able to compile Sierra 1.10 to estimate the declare fee.

## Notes for integrators

- **Fee estimates must be signed.** `__execute__` reads the agent key from the signature, so an estimate with `SKIP_VALIDATE` and an empty signature fails with `invalid signature`. Estimate agent transactions with validation on; in starknet.js, pass `{ skipValidate: false }`. See `demo/src/agent-signer.ts` for the `[pubkey, r, s]` signer.
- **Fees are not counted against the limit.** The limit bounds what the agent transfers. Fees for valid agent transactions come from the account's balance. Rule-breaking transactions are refused before they cost anything, but an active agent could still send many small valid payments, or set a high tip. Capping the fee and tip per transaction in `__validate__` is the next step (see below).
- **Revocation takes effect on the agent's next transaction.** `__execute__` re-checks it too, so no path around validation can spend after a revoke.

## Not in v1

- No cap on fees or tips per agent transaction yet (the plan's stretch goal).
- No KULT backend integration, no paymaster, no UI beyond the demo script.
- No audit. Testnet only; not for mainnet funds.

Good next steps: a fee and tip cap in validation, Sepolia USDC as a second token, paymaster support, and a "Revoke agent" button in Kult World that calls `revoke_agent` from the player's wallet.
