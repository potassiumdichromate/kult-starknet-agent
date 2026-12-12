/**
 * The agent-account demo.
 *
 *   1. Deploy the agent account. The owner funds it, sets the limits shared by all agents,
 *      adds `kult-agent-1` and allow-lists the merchant. The agent's policy: 4 STRK per
 *      payment, 10 STRK and 5 payments per day, fees capped at 1 STRK per transaction and
 *      3 STRK per day, merchant only.
 *   2. The agent pays 3 STRK.                         Succeeds.
 *   3. The agent tries 5 STRK.                        Blocked: over the per-payment cap.
 *   4. The agent pays 4 STRK.                         Succeeds; 7 of 10 STRK used today.
 *   5. The agent tries 4 STRK.                        Blocked: over the daily limit.
 *   6. The agent tries 1 STRK to someone else.        Blocked: recipient not allowed.
 *   7. The agent tries 1 STRK with a 1.5 STRK fee.    Blocked: over the fee cap.
 *   8. The owner revokes the agent.
 *   9. The agent tries 1 STRK.                        Blocked: agent revoked.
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
const DAY = 86_400;

/** kult-agent-1's policy. */
const POLICY = {
  maxPerPayment: 4n * ONE,
  limitPerDay: 10n * ONE,
  maxPaymentsPerDay: 5,
  maxFeePerTx: 1n * ONE, // the most one transaction may be charged, tip included
  maxTip: 1_000_000_000n, // FRI per unit of L2 gas
  feeLimitPerDay: 3n * ONE,
  expiresAt: 0, // never
  restrictRecipients: true,
  canSignMessages: false,
};
/** Limits shared by every agent on this account. */
const SHARED_LIMIT_PER_DAY = 20n * ONE;
const SHARED_FEE_LIMIT_PER_DAY = 5n * ONE;

// 7 STRK paid, plus enough left for the node to accept the 1.5 STRK fee attempt.
const FUNDING = BigInt(process.env.FUNDING_STRK || '12') * ONE;

const STATUS = ['Unknown', 'Active', 'Revoked', 'Expired', 'Paused'];
// Agent transactions estimate fees with validation on: the account reads the agent key
// from the signature, so an unsigned (SKIP_VALIDATE) estimate can't work. Tip 0 keeps the
// fee inside the agent's caps.
const SIGNED = { skipValidate: false, tip: 0 } as const;

config.set('logLevel', 'ERROR'); // quiet starknet.js tip-estimation warnings

type Result = { step: string; outcome: string; tx?: string; block?: number; rpcError?: string };
/** The block a transaction landed in, from its receipt. */
const blockOf = (receipt: { value: unknown }) => (receipt.value as { block_number?: number }).block_number;
const results: Result[] = [];

async function main() {
  console.log(bold(`\nKULT agent account on Starknet ${network === 'sepolia' ? 'Sepolia' : 'devnet'}`));
  info('RPC', rpcUrl);

  const owner = await ownerAccount();
  const merchant = process.env.MERCHANT_ADDRESS || owner.address;
  const stranger = '0x' + '5'.repeat(63); // an address the owner never allow-listed
  info('Owner wallet', owner.address);
  info('Merchant', merchant === owner.address ? `${merchant} ${dim('(the owner wallet stands in)')}` : merchant);

  // ── 1. Deploy, fund, set limits, add the agent ───────────────────────────────────────
  step(1, 'Deploy the agent account; the owner sets the limits and adds kult-agent-1');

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
    constructorCalldata: CallData.compile({ owner: owner.address, fee_token: STRK }),
  });
  const accountAddress = num.toHex64(deployed.contract_address);
  info('Agent account', accountAddress);
  link(contractLink(accountAddress));
  const deployReceipt = await provider.waitForTransaction(deployed.transaction_hash);
  results.push({ step: 'Deploy agent account', outcome: 'deployed', tx: deployed.transaction_hash, block: blockOf(deployReceipt) });

  const agentKey = randomPrivateKey(); // a demo key, generated fresh each run and never stored
  const agentSigner = new AgentSigner(agentKey);
  const agent = new Account({ provider, address: accountAddress, signer: agentSigner });
  const pubkey = agentSigner.publicKey;
  info('Agent key', `${pubkey} ${dim('(kult-agent-1)')}`);

  const setup = await owner.execute([
    {
      contractAddress: STRK,
      entrypoint: 'transfer',
      calldata: CallData.compile({ recipient: accountAddress, amount: cairo.uint256(FUNDING) }),
    },
    {
      contractAddress: accountAddress,
      entrypoint: 'set_shared_limit',
      calldata: CallData.compile({ token: STRK, limit: cairo.uint256(SHARED_LIMIT_PER_DAY), period: DAY }),
    },
    {
      contractAddress: accountAddress,
      entrypoint: 'set_shared_fee_limit',
      calldata: CallData.compile({ limit: SHARED_FEE_LIMIT_PER_DAY, period: DAY }),
    },
    { contractAddress: accountAddress, entrypoint: 'add_agent', calldata: [pubkey, ...policyCalldata()] },
    {
      contractAddress: accountAddress,
      entrypoint: 'set_recipient',
      calldata: CallData.compile({ pubkey, recipient: merchant, allowed: 1 }),
    },
  ]);
  const setupReceipt = await provider.waitForTransaction(setup.transaction_hash);
  results.push({ step: 'Owner sets up the agent', outcome: 'succeeded', tx: setup.transaction_hash, block: blockOf(setupReceipt) });
  ok(`Owner funded the account with ${strk(FUNDING)}, set shared limits, added kult-agent-1, allow-listed the merchant`);
  link(txLink(setup.transaction_hash));
  await showAgent(accountAddress, pubkey);

  // Fee bounds from a valid payment, reused below so the blocked attempts really are sent
  // to the node (rather than failing in fee estimation on our side).
  const bounds = (await agent.estimateInvokeFee(payment(merchant, 1n * ONE), SIGNED)).resourceBounds;
  info('Fee bound', `${strk(maxFee(bounds))} per payment ${dim(`(cap ${strk(POLICY.maxFeePerTx)})`)}`);

  // ── 2. Within the limits ──────────────────────────────────────────────────────────────
  step(2, 'The agent pays 3 STRK');
  await expectPaid(agent, payment(merchant, 3n * ONE), 'Agent pays 3 STRK');
  info('Remaining', bold(strk(await remaining(accountAddress, pubkey))) + ' today');

  // ── 3. Over the per-payment cap ───────────────────────────────────────────────────────
  step(3, 'The agent tries to pay 5 STRK in one payment');
  await expectBlocked(agent, payment(merchant, 5n * ONE), bounds, 'over per-payment cap', 'Agent tries 5 STRK');

  // ── 4. Within the limits again ────────────────────────────────────────────────────────
  step(4, 'The agent pays 4 STRK');
  await expectPaid(agent, payment(merchant, 4n * ONE), 'Agent pays 4 STRK');
  info('Remaining', bold(strk(await remaining(accountAddress, pubkey))) + ' today');

  // ── 5. Over the daily limit ───────────────────────────────────────────────────────────
  step(5, 'The agent tries to pay 4 STRK more (each payment is under the cap, the day is not)');
  await expectBlocked(agent, payment(merchant, 4n * ONE), bounds, 'over period limit', 'Agent tries 4 STRK more');

  // ── 6. Recipient not on the allow-list ────────────────────────────────────────────────
  step(6, 'The agent tries to pay 1 STRK to an address the owner never allowed');
  await expectBlocked(agent, payment(stranger, 1n * ONE), bounds, 'recipient not allowed', 'Agent pays a stranger');

  // ── 7. Fee over the cap ───────────────────────────────────────────────────────────────
  step(7, 'The agent tries to pay 1 STRK with fee bounds of 1.5 STRK');
  const greedy = scaleBounds(bounds, (3n * ONE) / 2n);
  info('Fee bound', `${strk(maxFee(greedy))} ${dim(`(cap ${strk(POLICY.maxFeePerTx)})`)}`);
  await expectBlocked(agent, payment(merchant, 1n * ONE), greedy, 'over fee cap', 'Agent tries a 1.5 STRK fee');

  // ── 8. Revoke ─────────────────────────────────────────────────────────────────────────
  step(8, 'The owner revokes the agent');
  const revoke = await owner.execute({ contractAddress: accountAddress, entrypoint: 'revoke_agent', calldata: [pubkey] });
  const revokeReceipt = await provider.waitForTransaction(revoke.transaction_hash);
  ok('kult-agent-1 revoked by the owner wallet');
  link(txLink(revoke.transaction_hash));
  results.push({ step: 'Owner revokes agent', outcome: 'succeeded', tx: revoke.transaction_hash, block: blockOf(revokeReceipt) });
  await showAgent(accountAddress, pubkey);

  // ── 9. Revoked ────────────────────────────────────────────────────────────────────────
  step(9, 'The agent tries to pay 1 STRK (within every limit)');
  await expectBlocked(agent, payment(merchant, 1n * ONE), bounds, 'agent revoked', 'Agent tries 1 STRK, revoked');

  // ── Summary ───────────────────────────────────────────────────────────────────────────
  console.log(`\n${bold('Summary')}`);
  for (const r of results) {
    console.log(`    ${r.step.padEnd(28)} ${r.outcome.padEnd(32)} ${dim(r.tx ? txLink(r.tx) ?? r.tx : 'no transaction, no fee')}`);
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
        // The class was declared by an earlier run when this one finds it already there.
        declareTx: declared.transaction_hash || previousDeclareTx(file, declared.class_hash),
        agentAccount: accountAddress,
        owner: owner.address,
        merchant,
        agentPublicKey: pubkey,
        policy: Object.fromEntries(Object.entries(POLICY).map(([k, v]) => [k, v.toString()])),
        sharedLimitPerDay: SHARED_LIMIT_PER_DAY.toString(),
        sharedFeeLimitPerDay: SHARED_FEE_LIMIT_PER_DAY.toString(),
        steps: results,
      },
      null,
      2,
    ) + '\n',
  );
  console.log(dim(`\n    Saved to ${file}\n`));
}

/** The declare transaction an earlier run saved for the same class, if any. */
function previousDeclareTx(file: string, classHash: string): string | undefined {
  try {
    const prev = JSON.parse(readFileSync(file, 'utf8'));
    return prev.classHash && BigInt(prev.classHash) === BigInt(classHash) ? prev.declareTx : undefined;
  } catch {
    return undefined;
  }
}

/** `AgentPolicy`, serialised in field order. */
function policyCalldata(): string[] {
  const u256 = (v: bigint) => [num.toHex(v & ((1n << 128n) - 1n)), num.toHex(v >> 128n)];
  return [
    STRK,
    ...u256(POLICY.maxPerPayment),
    ...u256(POLICY.limitPerDay),
    num.toHex(POLICY.maxPaymentsPerDay),
    num.toHex(DAY),
    num.toHex(POLICY.maxFeePerTx),
    num.toHex(POLICY.maxTip),
    num.toHex(POLICY.feeLimitPerDay),
    num.toHex(POLICY.expiresAt),
    POLICY.restrictRecipients ? '0x1' : '0x0',
    POLICY.canSignMessages ? '0x1' : '0x0',
  ];
}

function payment(to: string, amount: bigint): Call {
  return {
    contractAddress: STRK,
    entrypoint: 'transfer',
    calldata: CallData.compile({ recipient: to, amount: cairo.uint256(amount) }),
  };
}

/** The most a transaction with these bounds can be charged (tip 0), as the account counts it. */
function maxFee(b: ResourceBoundsBN): bigint {
  return (
    b.l1_gas.max_amount * b.l1_gas.max_price_per_unit +
    b.l2_gas.max_amount * b.l2_gas.max_price_per_unit +
    b.l1_data_gas.max_amount * b.l1_data_gas.max_price_per_unit
  );
}

/** The same bounds with the L2 gas price raised so the maximum fee is at least `target`. */
function scaleBounds(b: ResourceBoundsBN, target: bigint): ResourceBoundsBN {
  const others = b.l1_gas.max_amount * b.l1_gas.max_price_per_unit + b.l1_data_gas.max_amount * b.l1_data_gas.max_price_per_unit;
  const price = (target - others + b.l2_gas.max_amount - 1n) / b.l2_gas.max_amount;
  return { ...b, l2_gas: { ...b.l2_gas, max_price_per_unit: price } };
}

async function u256Call(contractAddress: string, entrypoint: string, calldata: string[]): Promise<bigint> {
  const [low, high] = await provider.callContract({ contractAddress, entrypoint, calldata });
  return BigInt(low) + (BigInt(high) << 128n);
}

const remaining = (account: string, pubkey: string) => u256Call(account, 'remaining', [pubkey]);
const strkBalance = (address: string) => u256Call(STRK, 'balance_of', [address]);

async function showAgent(account: string, pubkey: string) {
  const r = await provider.callContract({ contractAddress: account, entrypoint: 'get_agent', calldata: [pubkey] });
  const u256 = (i: number) => BigInt(r[i]) + (BigInt(r[i + 1]) << 128n);
  // policy: token, max_per_payment(2), limit(2), max_payments, period_secs, max_fee_per_tx,
  // max_tip, fee_limit, expires_at, restrict_recipients, can_sign_messages; then status,
  // period_start, spent(2), payments, fees.
  const status = STATUS[Number(r[13])];
  info('Agent status', status === 'Active' ? bold(status) : yellow(bold(status)));
  info(
    'Policy',
    `${strk(u256(1))} per payment, ${strk(u256(3))} and ${Number(r[5])} payments per ${Number(r[6]) / 3600}h, ` +
      `fees ≤ ${strk(BigInt(r[7]))}/tx and ${strk(BigInt(r[9]))}/day, ${r[11] !== '0x0' ? 'allow-listed recipients only' : 'any recipient'}`,
  );
  info('Used today', `${strk(u256(15))} in ${Number(r[17])} payments, ${strk(BigInt(r[18]))} of fees counted`);
}

async function expectPaid(agent: Account, call: Call, label: string) {
  const res = await agent.execute(call, SIGNED);
  const receipt = await provider.waitForTransaction(res.transaction_hash);
  if (!receipt.isSuccess()) throw new Error(`${label}: transaction ${res.transaction_hash} did not succeed`);
  ok(`${label}: succeeded`);
  link(txLink(res.transaction_hash));
  results.push({ step: label, outcome: 'succeeded', tx: res.transaction_hash, block: blockOf(receipt) });
}

/**
 * Sends a payment that the account must refuse in `__validate__`, and shows that nothing
 * reached the chain: same nonce, same balance.
 */
async function expectBlocked(agent: Account, call: Call, bounds: ResourceBoundsBN, reason: string, label: string) {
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
  const rpcError = `${caught.request.method} → error ${caught.code} "${caught.baseError.message}": '${reason}'`;
  info('Node said', dim(rpcError));

  const nonceAfter = await agent.getNonce('latest');
  const balanceAfter = await strkBalance(agent.address);
  if (BigInt(nonceAfter) !== BigInt(nonceBefore) || balanceAfter !== balanceBefore) {
    throw new Error('the blocked payment changed the nonce or balance');
  }
  info('On-chain', `nothing: nonce still ${BigInt(nonceAfter)}, balance still ${strk(balanceAfter)}, no fee paid`);
  results.push({ step: label, outcome: `blocked: ${reason}`, rpcError });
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
