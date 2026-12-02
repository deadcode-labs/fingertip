# Vendor

## WebDriverAgent

`WebDriverAgent/` is `packages/webdriveragent` from [appium/appium-ios](https://github.com/appium/appium-ios) (BSD licence, see `WebDriverAgent/LICENSE`), unchanged, at the commit in `WebDriverAgent.commit`. fingertip builds it from source on the developer's Mac and signs it with the developer's own team to drive a physical iPhone (`docs/device.md`). No signed binary ships.

The commit is part of the build stamp: changing it rebuilds WDA on every phone on next `connect`.

To bump it:

```bash
git clone --filter=blob:none --sparse https://github.com/appium/appium-ios /tmp/appium-ios
cd /tmp/appium-ios && git sparse-checkout set packages/webdriveragent
COMMIT=$(git rev-parse HEAD)
cd -
rm -rf Vendor/WebDriverAgent && mkdir Vendor/WebDriverAgent
(cd /tmp/appium-ios && git archive "$COMMIT" packages/webdriveragent) | tar -x --strip-components=2 -C Vendor/WebDriverAgent
echo "$COMMIT" > Vendor/WebDriverAgent.commit
```

Then connect to a phone and walk `docs/device.md`'s checks again.
