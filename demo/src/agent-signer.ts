import { Signer, ec, encode, num, type Call, type InvocationsSignerDetails, type Signature } from 'starknet';

/**
 * Signs transactions for one agent key. The agent account needs to know which agent's
 * policy applies, so every signature carries the agent's public key first:
 * `[agent_pubkey, r, s]`.
 */
export class AgentSigner extends Signer {
  readonly publicKey: string;

  constructor(privateKey: string) {
    super(privateKey);
    this.publicKey = ec.starkCurve.getStarkKey(privateKey);
  }

  override async signTransaction(
    transactions: Call[],
    details: InvocationsSignerDetails,
  ): Promise<Signature> {
    const sig = (await super.signTransaction(transactions, details)) as { r: bigint; s: bigint };
    return [this.publicKey, num.toHex(sig.r), num.toHex(sig.s)];
  }

  override async signDeployAccountTransaction(): Promise<Signature> {
    throw new Error('agent keys never deploy accounts');
  }

  override async signDeclareTransaction(): Promise<Signature> {
    throw new Error('agent keys never declare classes');
  }
}

/** A fresh random Stark private key, as hex. */
export function randomPrivateKey(): string {
  return `0x${encode.buf2hex(ec.starkCurve.utils.randomPrivateKey())}`;
}
