/**
 * Creates the Sepolia owner wallet used by the scripted demo: a fresh Stark key for an
 * OpenZeppelin account. The key goes into the git-ignored `.env` at the repo root and is
 * never printed. Prints the address to fund from the Starknet faucet.
 *
 * Safe to run twice: if `.env` already has an owner, it only prints the address and balance.
 */
import { appendFileSync, existsSync, readFileSync } from 'node:fs';
import { CallData, ec, hash, num } from 'starknet';
import { randomPrivateKey } from './agent-signer.js';
import { OZ_ACCOUNT_CLASS_HASH, STRK, envFile, provider } from './env.js';
import { bold, info, strk } from './ui.js';

async function main() {
  let address = process.env.OWNER_ADDRESS;

  if (!process.env.OWNER_PRIVATE_KEY) {
    // The OpenZeppelin account class must exist on the network we're deploying to.
    await provider.getClassByHash(OZ_ACCOUNT_CLASS_HASH);

    const privateKey = randomPrivateKey();
    const publicKey = ec.starkCurve.getStarkKey(privateKey);
    address = num.toHex64(
      hash.calculateContractAddressFromHash(
        publicKey,
        OZ_ACCOUNT_CLASS_HASH,
        CallData.compile({ public_key: publicKey }),
        0,
      ),
    );
    const prefix = existsSync(envFile) && !readFileSync(envFile, 'utf8').endsWith('\n') ? '\n' : '';
    appendFileSync(
      envFile,
      `${prefix}# Sepolia owner wallet for the scripted demo (OpenZeppelin account v1.0.0). Never commit.\n` +
        `OWNER_PRIVATE_KEY=${privateKey}\nOWNER_ADDRESS=${address}\n`,
    );
    console.log(bold('\nNew Sepolia owner key written to .env (not shown).'));
  } else {
    console.log(bold('\n.env already has an owner key.'));
  }

  const [low, high] = await provider.callContract({ contractAddress: STRK, entrypoint: 'balance_of', calldata: [address!] });
  info('Owner address', bold(address!));
  info('STRK balance', strk(BigInt(low) + (BigInt(high) << 128n)));
  console.log('\nFund this address with STRK on Starknet Sepolia, then run `npm run deploy-owner`.\n');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
