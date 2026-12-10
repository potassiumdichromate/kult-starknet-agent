const c = (code: number) => (s: string) => `\x1b[${code}m${s}\x1b[0m`;
export const bold = c(1);
export const dim = c(2);
export const green = c(32);
export const red = c(31);
export const yellow = c(33);
export const cyan = c(36);

export function step(n: number | string, title: string) {
  console.log(`\n${bold(cyan(`[${n}]`))} ${bold(title)}`);
}

export function info(label: string, value: string) {
  console.log(`    ${dim(label.padEnd(14))} ${value}`);
}

export function link(url: string | undefined) {
  if (url) console.log(`    ${dim('Voyager'.padEnd(14))} ${url}`);
}

export function ok(msg: string) {
  console.log(`    ${green('✔')} ${green(msg)}`);
}

export function blocked(msg: string) {
  console.log(`    ${red('✖')} ${red(bold(msg))}`);
}

export function strk(amount: bigint): string {
  const whole = amount / 10n ** 18n;
  const frac = (amount % 10n ** 18n).toString().padStart(18, '0').replace(/0+$/, '').slice(0, 4);
  return `${whole}${frac ? `.${frac}` : ''} STRK`;
}

export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
