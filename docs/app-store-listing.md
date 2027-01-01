# App Store listing draft (1.0.10)

Paste into App Store Connect. Counts are on the limit lines.
The public support site is `docs/index.html` and `docs/privacy.html`.
GitHub Pages also publishes every other file in this folder.

No em dashes in the copy below.

Live page checked: https://apps.apple.com/us/app/argus-crypto-tracker/id6793740171
Subtitle today: `Track crypto. Own your data.` One rating (5.0).

Another app is named Argus Portfolio Tracker. The subtitle has to carry
words the name does not already index (`crypto` and `tracker` are in the
name). Do not claim anything about the other app. Say what this one is.

Do not upload until `MARKETING_VERSION` in
`.github/workflows/testflight.yml` is `1.0.10`. Apple rejects further uploads
to a closed train.

The Home Screen widget is compiled in CI and is not embedded in this build.
Do not mention widgets in the listing until the App Group portal steps in
`docs/widget-setup.md` are done and the widget is embedded.

## Name (30)

`Argus Crypto Tracker` (21)

Leave it. Renaming now would throw away the listing, the one rating, and the
link people already have.

## Subtitle (30)

`Aave loans, staking & PnL` (25)

Search words the name does not have: Aave, loans, staking, PnL.

## Promotional Text (170)

`Private crypto net worth with no account. True 24h and 7d gains, Aave loan health, staking, and a hide-balances mode. Everything stays on your phone.` (149)

Promotional text can change without a new review. Use it the day the build
goes live, even before the description is approved, if the timing works.

## Keywords (100)

`portfolio,defi,wallet,liquidation,health factor,cost basis,net worth,bitcoin,grt,lpt,fifo,private` (97)

Comma-separated, no space after a comma. `crypto`, `tracker`, and `argus`
are left out because the name indexes them. `Aave`, `loans`, `staking`, and
`PnL` are left out because the subtitle already indexes them.

## Description (4000)

Paste from the first line of the block through "never touches your keys."
The first three lines are what the store shows before More. Each is short
enough to stay on one line on an iPhone. Do not paste this note.

No account. Your crypto stays on your phone.
True 24h and 7d gains. Aave health. Staking.
Hide balances. Refresh when you open the app.

SEE YOUR NET WORTH
A chart from real price history and your own records. Cash and crypto are broken out. Today and 7d show market gains only. Holdings you added are counted as deposits, not as profit. Pull down to refresh. Opening the app updates prices, staking, and loans, and keeps the last numbers on screen while that runs.

HIDE SMALL BALANCES
A wallet import can include dust. Hide holdings under $1, $10, $100, or an amount you choose. The list says how many are hidden. One tap shows them again. Your net worth still counts every holding. A coin with no price stays visible.

PRIVACY MODE
Tap the eye to hide dollar and token amounts on the portfolio, holdings, and loans. Shake to hide is optional in Settings. Face ID or your device passcode can lock the app.

ADD WHAT YOU HOLD
- Add a holding. Type how much of a coin you own.
- Import from a wallet. Paste a public address. Argus reads balances on Ethereum, Base, Arbitrum, Polygon, Optimism, Scroll, zkSync Era, Gnosis, Celo, Unichain, and Mode, plus native Plasma. Read only. It never asks for a seed phrase or a private key. Coins are matched by contract, not by ticker, so a look-alike cannot pass as the real coin.
- Import a CSV. Bring history across as date, type, asset, quantity, price.
- Add a loan by hand, or import one.

COST BASIS
Log buys, sells, and fees. The Profit and loss card leads with total unrealized gain or loss for holdings that have an entered price, then short-term and long-term realized gains. Switch FIFO, LIFO, and HIFO. The split between realized and unrealized changes. What you own does not.

STAKING AND LOANS
StakeWise vaults, Livepeer (LPT), and The Graph (GRT) count toward net worth and stay distinct from the liquid coin. Loans from Aave, Spark, Compound, Fluid, and Morpho count as collateral minus debt. Aave and Spark loans show health factor, liquidation prices, a liquidation buffer, a price-drop slider, and calculators for repay, add collateral, and withdraw. If the chain read fails, Aave loans can fall back to Aave's public API, and the card says so. Any other loan can be added by hand.

PRICES, CHARTS, ALERTS
Live prices for the top coins, a chart on each holding (week, month, three months), and headlines for that coin. Set a price alert, a loan health alert, a per-loan health floor, or an optional daily summary. The check runs on your phone. No server sees the target.

MARKET CYCLE
Open a free public Bitcoin cycle dashboard inside the app. It is a reference, separate from your portfolio. Argus does not send your holdings to it.

PRIVATE BY DESIGN
Holdings stay on this iPhone. No account, no sign-up, no tracking, no ads. Argus fetches public market data, public headlines, and, only if you ask, public wallet balances.

Argus is a tracker, not an exchange. It holds no funds, places no trades, and never touches your keys.

## What's New

`Argus now refreshes when you open it and when you pull down, without blanking the last numbers. Today and 7d show market gains with deposits left out. The Profit and loss card leads with total unrealized gain or loss. Hide balances with the eye button. Aave and Spark cards add a liquidation buffer, a target health factor, and add-collateral and withdraw calculators. Alerts can use a per-loan health floor and an optional daily summary.` (438)

Do not mention the rating prompt. It is a system dialog, not a feature.

## Screenshot plan

Six frames. Same layout on every frame so the set reads as one brand, not six ads.

- Canvas: 1320 x 2868 (6.9-inch iPhone, the size App Store Connect asks for).
- Background: `#0B0B0D` full bleed. That is the app's dark paper and the icon's near-black.
- Headline: one short benefit line, SF Pro Bold, about 72pt, color `#F5B13C` (the dark-mode amber), centered, safe margin at least 80pt from the top and the sides. No second line of marketing copy.
- Device: one iPhone frame, centered under the headline, screenshot in dark mode so the bezel sits on the same black. Same frame, same size, same vertical position on all six.
- Status bar: 9:41, full battery, no personal notifications.
- Data: Debug demo amounts launched with `-ArgusDemoScreenshots`. Round figures, a rising book, and a healthy Aave loan. Not a real wallet, not a customer's holdings, and not the old sample-portfolio mode. The app does not ship with fake data. The screenshots are staged.

`.github/workflows/app-store-screenshots.yml` captures these on a Mac runner from a Debug simulator build. That workflow does not upload to TestFlight. Appearance is forced to Dark for those launches only. `Scripts/compose-app-store-frame.swift` builds each 1320 x 2868 frame.

1. Headline on the image: `Net worth, updated on open.`
   Screen: `portfolio`. Hero net worth, positive Today and 7d gains, the chart, and a fresh Updated time.
2. Headline on the image: `See Aave loan health.`
   Screen: `loan`. Aave Ethereum health card in the healthy band, with liquidation prices.
3. Headline on the image: `Try a price drop first.`
   Screen: `whatif`. The same Aave card with the what-if slider near 25%, projected health, and the repay and collateral lines.
4. Headline on the image: `Staking stays distinct.`
   Screen: `staking`. Holdings with staked LPT, GRT delegations, and StakeWise.
5. Headline on the image: `True gains, not deposits.`
   Screen: `gains`. Today and 7d market gains, plus the Profit and loss card with unrealized total, realized gains, and the FIFO, LIFO, HIFO picker.
6. Headline on the image: `Hide balances in one tap.`
   Screen: `privacy`. Portfolio with Privacy Mode on, balances blurred, eye icon visible.

App Store caption under each shot: the same headline as the image. Do not add a second slogan.
