# Screen recording script: KULT agent account on Starknet Sepolia

Target length: 75 seconds (60–90). One terminal, one browser tab for Voyager.

## Before recording

- Terminal at `demo/`, font large, a dark theme, about 110 columns wide.
- `npm run demo:sepolia` waits for each transaction, so a live run takes 2–3 minutes. Record it live, then speed up the waiting stretches (or cut them) so the edit lands at 60–90 s. Never cut the lines that show results.
- Have the agent account and the 3 STRK payment open in Voyager in a second tab. Use the links from the new run's output (the README links are from the 10 December run).
- The owner wallet needs about 7 STRK per run (6 STRK moves into the new agent account).

## Shots

| Time | On screen | Voiceover |
|---|---|---|
| 0–8 s | README title and the KULT-on-Base vs Starknet table | "KULT agents already pay each other on Base. On Starknet, the spending rules live in the agent's account itself, so the chain enforces them." |
| 8–12 s | Type `npm run demo:sepolia`, press Enter | "One script, on Sepolia." |
| 12–24 s | Step 1: account deployed, owner adds kult-agent-1, status Active, policy line | "The player's wallet deploys an agent account and adds kult-agent-1: ten STRK a day, four STRK at most per payment." |
| 24–36 s | Step 2: payment succeeds, "7 STRK today" | "The agent pays three STRK. It goes through, and the account shows seven left for today." |
| 36–40 s | Switch to Voyager: the 3 STRK transaction | "There it is on Voyager." |
| 40–52 s | Step 3: red "Blocked by the account: over per-payment cap", the node's error 55, "nonce still 1 … no fee paid" | "Now it tries five. The account refuses it in validation. The node rejects it, it never reaches the chain, and the owner pays no fee." |
| 52–60 s | Step 4: owner revokes, status Revoked | "The player revokes the agent from their own wallet." |
| 60–70 s | Step 5: red "Blocked by the account: agent revoked", nonce and balance unchanged | "One STRK, well within the limits, and it's blocked: the agent is revoked." |
| 70–75 s | Summary table | "Limits and revoke, enforced by the account on Starknet. Next: fee caps and a revoke button in Kult World." |

## If something goes wrong on camera

- A public RPC rate-limits or times out: set `SEPOLIA_RPC_URL` in `.env` to another RPC 0.10 endpoint and run again. Each run deploys a fresh account, so a half-finished run leaves nothing to clean up.
- The script stops with "blocked, but not for the expected reason": don't record it; it printed the node's full error above that line.
