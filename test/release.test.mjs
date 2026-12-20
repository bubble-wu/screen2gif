import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));

// Do not inherit CI credentials, GITHUB_ENV or any developer keychain settings.
function run(script, env = {}, args = []) {
  const result = spawnSync('bash', [`native/ci/${script}.sh`, ...args], {
    cwd: root, env: { PATH: process.env.PATH, ...env }, encoding: 'utf8'
  });
  assert.ifError(result.error);
  return result;
}

test('unsigned regression builds are allowed but releases require both secrets', () => {
  assert.equal(run('import-signing-cert').status, 0);
  for (const env of [
    { SCREEN2GIF_SIGNING_REQUIRED: '1' },
    { SCREEN2GIF_CERTIFICATE: 'unused' },
    { SCREEN2GIF_CERTIFICATE_PASSWORD: 'unused' }
  ]) {
    const result = run('import-signing-cert', env);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /SCREEN2GIF_CERTIFICATE_PASSWORD/);
  }
});

test('signing setup refuses to modify the keychain outside hosted CI', () => {
  const result = run('import-signing-cert', {
    SCREEN2GIF_CERTIFICATE: 'unused',
    SCREEN2GIF_CERTIFICATE_PASSWORD: 'unused'
  });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /GitHub-hosted/);
});

test('release tags must match both CLI and app versions', { skip: process.platform !== 'darwin' }, () => {
  const cli = spawnSync('./bin/screen2gif', ['--version'], { cwd: root, encoding: 'utf8' });
  assert.equal(cli.status, 0);
  const tag = 'v' + cli.stdout.trim();
  const valid = run('verify-release-version', { GITHUB_REF_NAME: tag });
  assert.equal(valid.status, 0, valid.stderr);
  for (const wrong of [tag.slice(1), tag + '.1', '']) {
    assert.equal(run('verify-release-version', { GITHUB_REF_NAME: wrong }).status, 1);
  }
});
