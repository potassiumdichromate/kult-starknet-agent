import { config } from 'dotenv';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Account, RpcProvider } from 'starknet';

/** Repo root. Keys and RPC live in the git-ignored `.env` there. */
export const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
export const envFile = join(root, '.env');
config({ path: envFile, quiet: true });

export type Network = 'devnet' | 'sepolia';

/** STRK has the same address on devnet, Sepolia and mainnet. */
export const STRK = '0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d';

/** OpenZeppelin account v1.0.0, declared on Sepolia. Used for the demo owner wallet. */
export const OZ_ACCOUNT_CLASS_HASH =
  '0x05b4b537eaa2399e3aa99c4e2e0208ebd6c71bc1467938cd52c798c601e43564';

export const network: Network = process.argv.includes('--sepolia')
  ? 'sepolia'
  : (process.env.NETWORK as Network) || 'devnet';

const DEFAULT_RPC: Record<Network, string> = {
  devnet: 'http://127.0.0.1:5050/rpc',
  sepolia: 'https://starknet-sepolia.drpc.org',
};

export const rpcUrl =
  (network === 'sepolia' ? process.env.SEPOLIA_RPC_URL : process.env.DEVNET_RPC_URL) || DEFAULT_RPC[network];

export const provider = new RpcProvider({ nodeUrl: rpcUrl });

export function txLink(hash: string): string | undefined {
  return network === 'sepolia' ? `https://sepolia.voyager.online/tx/${hash}` : undefined;
}

export function contractLink(address: string): string | undefined {
  return network === 'sepolia' ? `https://sepolia.voyager.online/contract/${address}` : undefined;
}

/**
 * The owner: the player's wallet. On devnet, predeployed account #0. On Sepolia, the
 * account whose key `npm run new-owner` wrote to `.env`.
 */
export async function ownerAccount(): Promise<Account> {
  if (network === 'devnet') {
    const res = await fetch(rpcUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'devnet_getPredeployedAccounts', params: {} }),
    });
    const body = (await res.json()) as { result: { address: string; private_key: string }[] };
    const first = body.result[0];
    return new Account({ provider, address: first.address, signer: first.private_key });
  }
  const address = process.env.OWNER_ADDRESS;
  const key = process.env.OWNER_PRIVATE_KEY;
  if (!address || !key) {
    throw new Error('OWNER_ADDRESS and OWNER_PRIVATE_KEY must be set in .env (run `npm run new-owner`)');
  }
  return new Account({ provider, address, signer: key });
}
