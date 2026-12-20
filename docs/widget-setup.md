# Loan health widget: one-time setup

The widget extension (`Widget/`, target `ArgusWidget`) is built in PR CI but is
not embedded in the app yet. Version 1.0.8 adds a medium Net Worth + Health
Factor layout and privacy redaction. Embedding still needs the App Group.
To ship it, three things have to exist in the Apple Developer account, and
the TestFlight archive has to be signed so the App Group entitlement is kept.
CI cannot safely create the App Group for you. Do not embed the widget in
`project.yml` until the portal steps below are done, or TestFlight export
can fail.

## 1. Apple Developer portal (developer.apple.com, Certificates, Identifiers & Profiles)

1. Identifiers, App Groups, add: `group.com.paulbarba.cryptoledger`
   (description: Argus shared data).
2. Identifiers, App IDs, `com.paulbarba.cryptoledger`: enable the App Groups
   capability, Configure, tick `group.com.paulbarba.cryptoledger`, Save.
   Apple will say existing profiles become invalid; that is expected.
3. Identifiers, App IDs, add an App ID: `com.paulbarba.cryptoledger.widget`
   (description: Argus Widget), enable App Groups, Configure, tick the same
   group, Save.

No profiles need to be made by hand. The TestFlight workflow uses automatic
signing with the App Store Connect API key and creates them at export time.
The key must have the Admin or App Manager role so it can manage profiles.

## 2. Turn the widget on in the project

Merge the prepared branch `feat/1.0.7-widget-embed` (or apply its single
commit). It:

- embeds `ArgusWidget` in the `CryptoLedger` app target,
- adds `App/CryptoLedger.entitlements` and uses `Widget/ArgusWidget.entitlements`
  (both declare `group.com.paulbarba.cryptoledger`),
- signs the TestFlight archive with automatic signing and the API key, so
  the App Group entitlement is in the uploaded build. An unsigned archive
  loses entitlements at export, and the widget would then never see data.

## 3. Check

Run the TestFlight workflow, install the build, add the "Loan health" widget
to the Home Screen or Lock Screen, open Argus once so it refreshes, and the
widget should show your lowest health factor and the time it was updated.
The medium size also shows net worth. If Hide balances is on, the widget
redacts the dollar amount. Background refresh reloads timelines after a
read-only loan check. If it says "unknown" with "Open Argus to load your loans"
after a refresh, the App Group is not shared: recheck step 1.
