import { readFile } from "node:fs/promises";

// The untracked `infra/state-credentials.env` holds the R2 keys for the OpenTofu state bucket and
// names the CLI. It was written to be sourced by hand before `npm run deploy`; forgetting to left
// the deploy failing on `spawn terraform ENOENT` before it read anything. The scripts now read it
// themselves, as data rather than as shell: only `KEY=value` lines naming these keys are accepted,
// and anything already in the environment wins, so an explicit export still overrides the file.
const allowedKeys = new Set(["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "THREADING_INFRA_CLI"]);

export const stateCredentialsURL = new URL("../infra/state-credentials.env", import.meta.url);

/// Parses the file. Errors name the line and key, never a value.
export function parseStateCredentials(text) {
  const values = {};
  for (const [index, raw] of text.split(/\r?\n/u).entries()) {
    const line = raw.trim();
    if (line === "" || line.startsWith("#")) continue;
    const match = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$/u.exec(line);
    if (!match) throw new Error(`state-credentials.env line ${index + 1} is not KEY=value`);
    const [, key, rest] = match;
    if (!allowedKeys.has(key)) {
      throw new Error(`state-credentials.env line ${index + 1} sets ${key}, which only a shell may set`);
    }
    let value = rest.trim();
    const quoted = /^"(.*)"$/u.exec(value) ?? /^'(.*)'$/u.exec(value);
    if (quoted) value = quoted[1];
    // Sourcing would expand these; reading as data cannot, so refuse rather than guess.
    if (/[$`\\]/u.test(value)) {
      throw new Error(`state-credentials.env line ${index + 1} needs shell expansion for ${key}`);
    }
    values[key] = value;
  }
  return values;
}

/// The infrastructure CLI and the environment to run it in: `base` plus the file's keys for
/// anything `base` does not already set. A missing file is the CI path, where the secret manager
/// exports the same variables.
export async function infraEnvironment(base = process.env, url = stateCredentialsURL) {
  let file = {};
  try {
    file = parseStateCredentials(await readFile(url, "utf8"));
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }
  const environment = { ...base };
  for (const [key, value] of Object.entries(file)) {
    if (environment[key] === undefined || environment[key] === "") environment[key] = value;
  }
  return { cli: environment.THREADING_INFRA_CLI || "terraform", environment };
}
