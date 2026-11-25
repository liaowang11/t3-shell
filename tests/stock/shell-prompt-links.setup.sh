# T3 Shell prompt links with repository resolution, and the HTML clipboard flavor pasted into the
# stock web composer. The bootstrapped project's origin remote names github.com/acme/fixture, so
# stock derives its repository identity offline (no fetch, no insteadOf). The scripted Claude
# provider runs the turns; fake-codex.mjs makes a ready `codex` instance with two models, so a
# Codex model hint can resolve.
export FAKE_PROVIDER_CODEX_HOME=$FIXTURE/codex-home FAKE_PROVIDER_CODEX_BIN=fake
source "$here/fake-provider.sh"
git init -q -b main fixture
(cd fixture && echo readme > README.md && printf 'Mention fixture bytes\n' > 'mention fixture.txt' &&
   git add . && git commit -qm init && git remote add origin https://github.com/acme/fixture.git)
printf '{"default": "PROMPT-LINKS-ACK reply.", "rules": []}\n' > fake-script.json
fake_provider_start fake-script.json
export T3_TEST_LINKS=$FIXTURE/fixture
T3_BOOTSTRAP_DIR=$FIXTURE/fixture
