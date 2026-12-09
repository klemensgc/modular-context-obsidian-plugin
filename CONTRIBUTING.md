# Contributing to modularOS

modularOS is young and has run on a small number of Macs. Reports from real Macs help the most, and small fixes
are welcome.

- To test it, follow [TESTING.md](TESTING.md).
- To report a bug, open an issue with the **Bug report** template.
- To report a security problem, use a private advisory: [SECURITY.md](SECURITY.md).
- To propose a fix, read on.

## How this repository works

This repository is published from the authors' working repository: one commit per release. That has one
consequence you should know before you start: **a pull request is never merged with the button on GitHub.** A
maintainer applies your commits in the working repository, with you as their author, and they come back here in
the next release. Your pull request is then closed with a comment that names the release. Closed is the expected
end, not a rejection.

## Proposing a fix

1. Fork the repository and branch from `main`: `fix/short-name`.
2. Make one change. A pull request that fixes one thing gets in quickly; one that fixes five waits for all five.
3. Run the tests for the parts you touched (below) and say which ones you ran.
4. Open the pull request against `main` and fill in the template.

A maintainer reads the diff before running anything. Expect questions in the pull request.

### Please don't change

- `start.sh`: it is generated from `enabler/bin/modularos-setup` by `enabler/scripts/zloz-start.sh`. Change the
  source and say so; we regenerate the file.
- `LICENSE`, `NOTICE.md`, `apps/macos/VERSION`, `apps/macos/BUILDNUMBER`, and anything under `.github/`.
- `package-lock.json` and other lock files, unless the fix is the dependency. Then say why.
- The hooks (`dock-hook.cjs`) and the installer run with the user's permissions. Changes there are welcome but get
  the slowest review.

### Please keep

- Text the user sees in plain English. Nothing in the widget smaller than 12 pt.
- Test data invented. No real session files, prompts, names, home folder paths, tokens or keys, in code, tests,
  fixtures or screenshots.
- New dependencies out, unless we agreed on one in an issue first.

Comments in the code and some script, file and flag names are in Polish. You don't have to write Polish; English
comments are fine.

### Tests

From the root of the repository:

```bash
(cd core && npm ci && npm run test:daemon)                     # agents service (each test file: 120 s limit)
(cd core && npx tsc --noEmit -p packages/daemon)               # types
(cd core && npm run test:plugin)                               # Obsidian plugin
apps/macos/scripts/test.sh                                     # app: swift test and script guards
bash scripts/test-zbuduj.sh                                    # build script
bash scripts/test-aktualizuj.sh                                # update script
bash scripts/test-odinstaluj.sh                                # uninstall script
MO_SETUP_SANDBOX_ONLY=1 bash enabler/test/test-setup.sh        # installer engine, on stubs in /private/tmp
MO_SETUP_SANDBOX_ONLY=1 bash enabler/test/test-start.sh        # start.sh
MO_SETUP_SANDBOX_ONLY=1 bash enabler/vault/test/test-vault.sh  # starter vault
```

A build (`scripts/zbuduj.sh`) runs only the smoke tests on the built app. Before a pull request that touches the
app or the agents service, build once with `scripts/zbuduj.sh --testy`: it also runs the full unit test suite on the
node bundled in the app.

Run the installer engine only with `MO_SETUP_SANDBOX_ONLY=1`: without it, it really installs tools on your Mac.
A test that fails only on a time limit on a busy Mac is worth running a second time before you report it.

## Credit

Your commits keep your name and email as author in the working repository. Use your GitHub no-reply address
(GitHub › Settings › Emails) if you don't want your own address there. The release commit in this repository
names you as co-author, and the release notes link to your pull request. If you would rather not be named, say so
in the pull request.

## License

By contributing you agree that your contribution is licensed under the MIT License, like the rest of the
project.
