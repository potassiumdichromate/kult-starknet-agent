/**
 * The three-payment demo.
 *
 *   1. Deploy the agent account; the owner funds it and adds agent `kult-agent-1`
 *      with 10 STRK per day and a 4 STRK cap per payment.
 *   2. The agent pays 3 STRK. Succeeds; 7 STRK left today.
 *   3. The agent tries 5 STRK. Blocked by the account: over the per-payment cap.
 *   4. The owner revokes the agent.
 *   5. The agent tries 1 STRK. Blocked: agent revoked.
 *
 * Blocked payments are refused in `__validate__`, so the node rejects them before they
 * reach the chain: no transaction, no fee, no explorer link. The script proves it by
 * showing the account's nonce and balance are unchanged.
 */
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  Account,
  CallData,
  cairo,
  config,
  num,
  RpcError,
  shortString,
  type Call,
  type ResourceBoundsBN,
} from 'starknet';
import { AgentSigner, randomPrivateKey } from './agent-signer.js';
import { STRK, contractLink, network, ownerAccount, provider, root, rpcUrl, txLink } from './env.js';
import { blocked, bold, dim, info, link, ok, step, strk, yellow } from './ui.js';

const ONE = 10n ** 18n;
const LIMIT_PER_DAY = 10n * ONE;
const CAP_PER_PAYMENT = 4n * ONE;
const DAY = 86_400;
const FUNDING = BigInt(process.env.FUNDING_STRK || '6') * ONE; // 3 STRK paid + fees, with room to spare

const STATUS = ['Unknown', 'Active', 'Revoked', 'Expired'];
const SIGNED = { skipValidate: false } as const;

config.set('logLevel', 'ERROR'); // quiet starknet.js tip-estimation warnings

type Result = { step: string; outcome: string; tx?: string };
const results: Result[] = [];

async function main() {
  console.log(bold(`\nKULT agent account on Starknet ${network === 'sepolia' ? 'Sepolia' : 'devnet'}`));
  info('RPC', rpcUrl);

  const owner = await ownerAccount();
  const merchant = process.env.MERCHANT_ADDRESS || owner.address;
  info('Owner wallet', owner.address);
  info('Merchant', merchant === owner.address ? `${merchant} ${dim('(the owner wallet stands in)')}` : merchant);

  // ── 1. Deploy, fund, add the agent ────────────────────────────────────────────────
  step(1, 'Deploy the agent account; the owner adds kult-agent-1 (10 STRK/day, 4 STRK cap)');

  const sierra = JSON.parse(readFileSync(join(root, 'target/dev/kult_agent_AgentAccount.contract_class.json'), 'utf8'));
  const casm = JSON.parse(readFileSync(join(root, 'target/dev/kult_agent_AgentAccount.compiled_contract_class.json'), 'utf8'));

  const declared = await owner.declareIfNot({ contract: sierra, casm });
  if (declared.transaction_hash) {
    await provider.waitForTransaction(declared.transaction_hash);
    info('Declared', declared.class_hash);
    link(txLink(declared.transaction_hash));
  } else {
    info('Class', `${declared.class_hash} ${dim('(already declared)')}`);
  }

  const deployed = await owner.deployContract({
    classHash: declared.class_hash,
    constructorCalldata: CallData.compile({ owner: owner.address }),
  });
  const accountAddress = num.toHex64(deployed.contract_address);
  info('Agent account', accountAddress);
  link(contractLink(accountAddress));
  results.push({ step: 'Deploy agent account', outcome: 'deployed', tx: deployed.transaction_hash });

  const agentKey = randomPrivateKey(); // a demo key, generated fresh each run and never stored
  const agentSigner = new AgentSigner(agentKey);
  const agent = new Account({ provider, address: accountAddress, signer: agentSigner });
  info('Agent key', `${agentSigner.publicKey} ${dim('(kult-agent-1)')}`);

  const setup = await owner.execute([
    {
      contractAddress: STRK,
      entrypoint: 'transfer',
      calldata: CallData.compile({ recipient: accountAddress, amount: cairo.uint256(FUNDING) }),
    },
    {
      contractAddress: accountAddress,
      entrypoint: 'add_agent',
      calldata: CallData.compile({
        pubkey: agentSigner.publicKey,
        token: STRK,
        limit_per_period: cairo.uint256(LIMIT_PER_DAY),
        period_secs: DAY,
        max_per_tx: cairo.uint256(CAP_PER_PAYMENT),
        expires_at: 0,
      }),
    },
  ]);
  await provider.waitForTransaction(setup.transaction_hash);
  ok(`Owner funded the account with ${strk(FUNDING)} and added kult-agent-1`);
  link(txLink(setup.transaction_hash));
  results.push({ step: 'Owner funds + adds agent', outcome: 'succeeded', tx: setup.transaction_hash });
  await showAgent(accountAddress, agentSigner.publicKey);

  // ── 2. Within the limit ───────────────────────────────────────────────────────────
  step(2, 'The agent pays 3 STRK');
  // Fee bounds from a valid payment, reused below so the blocked attempts really are sent
  // to the node (rather than failing in fee estimation on our side).
  // Agent transactions estimate fees with validation on: the account reads the agent key
  // from the signature, so an unsigned (SKIP_VALIDATE) estimate can't work.
  const bounds = (await agent.estimateInvokeFee(payment(merchant, 1n * ONE), SIGNED)).resourceBounds;

  const paid = await agent.execute(payment(merchant, 3n * ONE), SIGNED);
  await provider.waitForTransaction(paid.transaction_hash);
  ok('Payment of 3 STRK succeeded');
  link(txLink(paid.transaction_hash));
  results.push({ step: 'Agent pays 3 STRK', outcome: 'succeeded', tx: paid.transaction_hash });
  info('Remaining', bold(strk(await remaining(accountAddress, agentSigner.publicKey))) + ' today');

  // ── 3. Over the cap ───────────────────────────────────────────────────────────────
  step(3, 'The agent tries to pay 5 STRK');
  await expectBlocked(agent, payment(merchant, 5n * ONE), bounds, 'over per-payment cap');
  results.push({ step: 'Agent tries 5 STRK', outcome: 'blocked: over per-payment cap' });

  // ── 4. Revoke ─────────────────────────────────────────────────────────────────────
  step(4, 'The owner revokes the agent');
  const revoke = await owner.execute({
    contractAddress: accountAddress,
    entrypoint: 'revoke_agent',
    calldata: [agentSigner.publicKey],
  });
  await provider.waitForTransaction(revoke.transaction_hash);
  ok('kult-agent-1 revoked by the owner wallet');
  link(txLink(revoke.transaction_hash));
  results.push({ step: 'Owner revokes agent', outcome: 'succeeded', tx: revoke.transaction_hash });
  await showAgent(accountAddress, agentSigner.publicKey);

  // ── 5. Revoked ────────────────────────────────────────────────────────────────────
  step(5, 'The agent tries to pay 1 STRK (within its limits)');
  await expectBlocked(agent, payment(merchant, 1n * ONE), bounds, 'agent revoked');
  results.push({ step: 'Agent tries 1 STRK', outcome: 'blocked: agent revoked' });

  // ── Summary ───────────────────────────────────────────────────────────────────────
  console.log(`\n${bold('Summary')}`);
  for (const r of results) {
    console.log(`    ${r.step.padEnd(26)} ${r.outcome.padEnd(32)} ${dim(r.tx ? txLink(r.tx) ?? r.tx : 'no transaction, no fee')}`);
  }

  const out = join(root, 'demo', 'deployments');
  mkdirSync(out, { recursive: true });
  const file = join(out, `${network}.json`);
  writeFileSync(
    file,
    JSON.stringify(
      {
        network,
        date: new Date().toISOString(),
        classHash: declared.class_hash,
        declareTx: declared.transaction_hash || undefined,
        agentAccount: accountAddress,
        owner: owner.address,
        agentPublicKey: agentSigner.publicKey,
        steps: results,
      },
      null,
      2,
    ) + '\n',
  );
  console.log(dim(`\n    Saved to ${file}\n`));
}

function payment(to: string, amount: bigint): Call {
  return {
    contractAddress: STRK,
    entrypoint: 'transfer',
    calldata: CallData.compile({ recipient: to, amount: cairo.uint256(amount) }),
  };
}

async function remaining(account: string, pubkey: string): Promise<bigint> {
  const [low, high] = await provider.callContract({ contractAddress: account, entrypoint: 'remaining', calldata: [pubkey] });
  return BigInt(low) + (BigInt(high) << 128n);
}

async function showAgent(account: string, pubkey: string) {
  const r = await provider.callContract({ contractAddress: account, entrypoint: 'get_agent', calldata: [pubkey] });
  const u256 = (i: number) => BigInt(r[i]) + (BigInt(r[i + 1]) << 128n);
  // token, limit(2), period_secs, max_per_tx(2), expires_at, spent(2), period_start, status
  const status = STATUS[Number(r[10])];
  info('Agent status', status === 'Active' ? bold(status) : yellow(bold(status)));
  info('Policy', `${strk(u256(1))} per ${Number(r[3]) / 3600}h, ${strk(u256(4))} per payment`);
  info('Spent today', strk(u256(7)));
}

async function strkBalance(address: string): Promise<bigint> {
  const [low, high] = await provider.callContract({ contractAddress: STRK, entrypoint: 'balance_of', calldata: [address] });
  return BigInt(low) + (BigInt(high) << 128n);
}

/**
 * Sends a payment that the account must refuse in `__validate__`, and shows that nothing
 * reached the chain: same nonce, same balance.
 */
async function expectBlocked(agent: Account, call: Call, bounds: ResourceBoundsBN, reason: string) {
  const nonceBefore = await agent.getNonce('latest');
  const balanceBefore = await strkBalance(agent.address);

  let caught: unknown;
  try {
    // Fixed fee bounds, so the transaction goes straight to the node's add-transaction call.
    const res = await agent.execute(call, { resourceBounds: bounds, tip: 0 });
    // Should never get here. If it does, wait and report honestly.
    await provider.waitForTransaction(res.transaction_hash);
    throw new Error(`payment was NOT blocked (tx ${res.transaction_hash})`);
  } catch (e) {
    caught = e;
  }

  // The node must refuse it as a validation failure (code 55), not an execution revert.
  if (!(caught instanceof RpcError) || !caught.isType('VALIDATION_FAILURE')) {
    throw caught;
  }
  const message = caught.message;
  if (!decodeReasons(message).includes(reason)) {
    console.log(dim(message));
    throw new Error(`blocked, but not for the expected reason "${reason}"`);
  }
  blocked(`Blocked by the account: ${reason}`);
  info('Node said', dim(`${caught.request.method} → error ${caught.code} "${caught.baseError.message}": '${reason}'`));

  const nonceAfter = await agent.getNonce('latest');
  const balanceAfter = await strkBalance(agent.address);
  if (BigInt(nonceAfter) !== BigInt(nonceBefore) || balanceAfter !== balanceBefore) {
    throw new Error('the blocked payment changed the nonce or balance');
  }
  info('On-chain', `nothing: nonce still ${BigInt(nonceAfter)}, balance still ${strk(balanceAfter)}, no fee paid`);
}

/** Every Cairo short string that appears as a hex felt in the node's error. */
function decodeReasons(message: string): string[] {
  const out = new Set<string>();
  for (const hex of message.match(/0x[0-9a-fA-F]{2,62}/g) ?? []) {
    try {
      const s = shortString.decodeShortString(hex);
      if (/^[\x20-\x7e]+$/.test(s)) out.add(s);
    } catch {
      /* not a short string */
    }
  }
  for (const quoted of message.match(/'([\x20-\x26\x28-\x7e]{1,31})'/g) ?? []) out.add(quoted.slice(1, -1));
  return [...out];
}

main().catch((e) => {
  console.error(`\n${e instanceof Error ? e.stack ?? e.message : e}`);
  process.exit(1);
});
