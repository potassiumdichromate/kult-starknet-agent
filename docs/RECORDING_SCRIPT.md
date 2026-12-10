# Demo script: KULT agent account on Starknet Sepolia

Target length: 85 seconds (60–90). One terminal, one browser tab for Voyager.

The story in one line: **an agent key can leak or misbehave, and with Starknet's native account abstraction the account itself, not KULT's backend, decides what that key may do.**

## Before recording

- Terminal at `demo/`, font large, a dark theme, about 120 columns wide.
- `npm run demo:sepolia` waits for each transaction, so a live run takes 3–4 minutes. Record it live, then speed up the waiting stretches (or cut them) so the edit lands at 60–90 s. Never cut the lines that show results.
- Have the agent account and the 3 STRK payment open in Voyager in a second tab. Use the links from the new run's output (the README links are from the 10 December run).
- The owner wallet needs about 13 STRK per run (12 STRK moves into the new agent account; the owner can `withdraw` it back).

## Shots

| Time | On screen | Voiceover |
|---|---|---|
| 0–9 s | README title and the KULT-on-Base vs Starknet table | "KULT agents pay each other for work. On Starknet every account is a contract, so the agent's spending rules can live in its own account, and the chain enforces them." |
| 9–12 s | Type `npm run demo:sepolia`, press Enter | "One script, live on Sepolia." |
| 12–24 s | Step 1: account deployed, owner sets limits, policy line | "The player's wallet deploys an agent account and gives kult-agent-1 a policy: four STRK per payment, ten a day, five payments a day, capped fees, and only the merchant as recipient." |
| 24–31 s | Step 2: 3 STRK succeeds | "The agent pays three STRK. Through." |
| 31–35 s | Voyager: the 3 STRK transaction | "There it is on-chain." |
| 35–44 s | Step 3: red "over per-payment cap", error 55, "nonce still 1 … no fee paid" | "It tries five in one go. The account's validate function refuses it. The node rejects it, nothing reaches the chain, and no fee is paid." |
| 44–50 s | Step 4: 4 STRK succeeds, "3 STRK today" | "Four STRK is fine: seven spent today." |
| 50–57 s | Step 5: red "over period limit" | "Another four is under the per-payment cap, but over the day's limit. Refused." |
| 57–64 s | Steps 6 and 7: red "recipient not allowed", red "over fee cap" | "Paying someone the owner never approved: refused. Trying to burn the balance with a 1.5 STRK fee: refused too. Fees and tips are capped per transaction and per day." |
| 64–72 s | Step 8: owner revokes, status Revoked | "The player revokes the agent from their own wallet." |
| 72–79 s | Step 9: red "agent revoked" | "One STRK, inside every limit, and it's blocked. That key is dead." |
| 79–85 s | Summary table | "Caps, limits, allow-lists, fee budgets and revoke, all enforced by the account itself. That's the base for KULT's agent economy on Starknet." |

## If something goes wrong on camera

- A public RPC rate-limits or times out: set `SEPOLIA_RPC_URL` in `.env` to another RPC 0.10 endpoint and run again. Each run deploys a fresh account, so a half-finished run leaves nothing to clean up.
- The script stops with "blocked, but not for the expected reason": don't record it; it printed the node's full error above that line.
