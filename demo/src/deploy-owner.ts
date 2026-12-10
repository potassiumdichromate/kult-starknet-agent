/**
 * Deploys the Sepolia owner wallet created by `npm run new-owner`, once it holds STRK.
 * The deploy-account fee is paid from the address's own balance.
 */
import { Account, CallData, ec } from 'starknet';
import { OZ_ACCOUNT_CLASS_HASH, STRK, contractLink, provider, txLink } from './env.js';
import { bold, info, link, ok, strk } from './ui.js';

async function main() {
  const key = process.env.OWNER_PRIVATE_KEY;
  const address = process.env.OWNER_ADDRESS;
  if (!key || !address) throw new Error('run `npm run new-owner` first');

  const [low, high] = await provider.callContract({ contractAddress: STRK, entrypoint: 'balance_of', calldata: [address] });
  const balance = BigInt(low) + (BigInt(high) << 128n);
  info('Owner address', address);
  info('STRK balance', strk(balance));
  if (balance === 0n) throw new Error('no STRK yet: fund the address from the Starknet Sepolia faucet');

  try {
    const classHash = await provider.getClassHashAt(address);
    ok(`Already deployed (class ${classHash})`);
    link(contractLink(address));
    return;
  } catch {
    /* not deployed yet */
  }

  const publicKey = ec.starkCurve.getStarkKey(key);
  const owner = new Account({ provider, address, signer: key });
  const res = await owner.deployAccount({
    classHash: OZ_ACCOUNT_CLASS_HASH,
    constructorCalldata: CallData.compile({ public_key: publicKey }),
    addressSalt: publicKey,
  });
  await provider.waitForTransaction(res.transaction_hash);
  ok(bold('Owner wallet deployed'));
  link(txLink(res.transaction_hash));
  link(contractLink(address));
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
