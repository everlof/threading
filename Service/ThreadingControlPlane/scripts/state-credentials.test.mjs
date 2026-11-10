import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import test from "node:test";
import { infraEnvironment, parseStateCredentials } from "./state-credentials.mjs";

const file = `# R2 S3 credentials for the OpenTofu state bucket.
# Untracked on purpose.
export AWS_ACCESS_KEY_ID=test-access-key
export AWS_SECRET_ACCESS_KEY="test-secret-key"
THREADING_INFRA_CLI='tofu'
`;

async function scratch(text) {
  const directory = await mkdtemp(join(tmpdir(), "state-credentials-"));
  const path = join(directory, "state-credentials.env");
  if (text !== undefined) await writeFile(path, text);
  return { url: pathToFileURL(path), remove: () => rm(directory, { recursive: true, force: true }) };
}

test("reads the file a shell would source, as data", () => {
  assert.deepEqual(parseStateCredentials(file), {
    AWS_ACCESS_KEY_ID: "test-access-key",
    AWS_SECRET_ACCESS_KEY: "test-secret-key",
    THREADING_INFRA_CLI: "tofu",
  });
});

test("refuses anything but the state keys, and never quotes a value", () => {
  assert.throws(() => parseStateCredentials("export PATH=/tmp/evil\n"), /line 1 sets PATH/u);
  assert.throws(() => parseStateCredentials("export AWS_ACCESS_KEY_ID=$(cat key)\n"), /shell expansion/u);
  assert.throws(() => parseStateCredentials("source other.env\n"), /line 1 is not KEY=value/u);
  try {
    parseStateCredentials("export AWS_SECRET_ACCESS_KEY=$secret-value\n");
    assert.fail("expected a refusal");
  } catch (error) {
    assert.ok(!error.message.includes("secret-value"));
  }
});

test("the file fills in what the environment leaves unset, and an export still wins", async () => {
  const credentials = await scratch(file);
  try {
    const filled = await infraEnvironment({ HOME: "/home/test" }, credentials.url);
    assert.equal(filled.cli, "tofu");
    assert.equal(filled.environment.AWS_SECRET_ACCESS_KEY, "test-secret-key");
    assert.equal(filled.environment.HOME, "/home/test");
    const overridden = await infraEnvironment({ THREADING_INFRA_CLI: "terraform", AWS_ACCESS_KEY_ID: "ci" },
                                              credentials.url);
    assert.equal(overridden.cli, "terraform");
    assert.equal(overridden.environment.AWS_ACCESS_KEY_ID, "ci");
    assert.equal(overridden.environment.AWS_SECRET_ACCESS_KEY, "test-secret-key");
  } finally {
    await credentials.remove();
  }
});

test("without the file, CI's environment is used unchanged", async () => {
  const missing = await scratch(undefined);
  try {
    const result = await infraEnvironment({ AWS_ACCESS_KEY_ID: "ci" }, missing.url);
    assert.equal(result.cli, "terraform");
    assert.deepEqual(result.environment, { AWS_ACCESS_KEY_ID: "ci" });
  } finally {
    await missing.remove();
  }
});
