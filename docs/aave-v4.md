# Aave V4 reads in Argus

Verified 2027-01-01 against the official `aave/aave-v4` interfaces, live
`eth_call` on `https://ethereum-rpc.publicnode.com`, and Aave's public V4
GraphQL API. No API key is used.

## Model

A hub holds liquidity. A spoke is the user-facing market. A reserve is one
asset on one spoke, keyed by `(chain, spoke, reserveId)`. The same token can
appear on several spokes, so Argus never keys a V4 reserve by symbol.

Risk config is versioned. A position stays pinned to its
`dynamicConfigKey` until a health-decreasing action, so health math uses
`getDynamicReserveConfig(reserveId, userPosition.dynamicConfigKey)`, not the
reserve's latest key.

`getUserSuppliedAssets` is the user's balance (principal plus accrued
interest). Withdrawable is a different figure and is not used for net worth.

`getUserAccountData` totals can be zero when the user still has a supply
whose collateral flag is off. Argus always walks the spoke reserves, the
same way a V3 refresh does when account totals are zero.

## Test wallet

Wallet `0xa6f8509c623e23019f52f8e5d7776ca05641c359` (ethmeupscotty.eth) on
Ethereum Main spoke `0x94e7A5dCbE816e498b89aB752661904E2F56c485`.

Live `getUserAccountData` on 2027-01-01 decoded to:

- health factor about 1.9235
- average collateral factor about 0.8351
- total collateral about $242,695.52
- total debt about $105,372.67
- collateral legs: 59.5145 wstETH and 2.4945 cbBTC
- debt leg: about 105,507 USDT

## Spoke account data

`getUserAccountData(address)` selector `0xbf92857c`, same selector as V3,
different return shape. Seven words:

| Word | Field | Scale |
| --- | --- | --- |
| 0 | riskPremium | BPS |
| 1 | avgCollateralFactor | WAD (1e18) |
| 2 | healthFactor | WAD (1e18) |
| 3 | totalCollateralValue | USD * 1e26 |
| 4 | totalDebtValueRay | USD * 1e26 * 1e27 = 1e53 |
| 5 | activeCollateralCount | count |
| 6 | borrowCount | count |

## Per reserve views on the spoke

| Function | Selector |
| --- | --- |
| `getReserveCount()` | `0x99806546` |
| `getReserve(uint256)` | `0x77778db3` |
| `getUserSuppliedAssets(uint256,address)` | `0xf1568a89` |
| `getUserTotalDebt(uint256,address)` | `0x9b7172a6` |
| `getUserReserveStatus(uint256,address)` | `0xa2a522f1` |
| `getUserPosition(uint256,address)` | `0x869da9db` |
| `getDynamicReserveConfig(uint256,uint32)` | `0xec17bb00` |
| `ORACLE()` | `0x38013f02` |

Oracle `getReservePrice(uint256)` selector `0xd45c35ff`. Main spoke oracle
`0x99b2b6cea9c3d2fd8f4d90f86741c44b212a6127`, 8 decimals.

`getReserve` returns underlying, hub, assetId, decimals, collateralRisk,
flags, dynamicConfigKey. Hub for Main is Core
`0xCca852Bc40e560adC3b1Cc58CA5b55638ce826c9`.

Main reserve ids used by the test wallet: wstETH `1`, cbBTC `4`, USDT `8`.
Pinned collateral factors at verification: wstETH 82%, cbBTC 85%.

## Enumerating spokes

Spokes are listed by the public no-key API, not hardcoded as the live
source:

- `https://api.v4.aave.com/graphql`
- alias `https://api.aave.com/graphql`

`https://api.v3.aave.com/graphql` is V3 only. Introspection has no
`spokes` or `userPositions` field.

Query:

```
{ spokes(request: { query: { chainIds: [1] } }) { name address chain { chainId } } }
```

If the API is down, Argus uses the last cached list, then a bundled
fallback of the Ethereum and Base spokes known on 2027-01-01. Two Ethereum
spokes are both named Bluechip; when names collide the label includes a
short address suffix.

V4 subgraphs need a Graph API key and are not used.

## Public V4 API fallback

When a spoke chain read fails, Argus asks the same V4 GraphQL API for
`userPositions`, `userSupplies`, and `userBorrows`. The card shows the
same notice as the V3 fallback: the figures came from Aave's public API
because the chain read failed. An API answer is never treated as a full
chain read, so it cannot clear a loan.

Working `userPositions` variables:

```
{"r":{"user":"0x...","filter":{"chainIds":[1]},"orderBy":{"netCollateral":"DESC"}}}
```

`filter` is a oneof: pass exactly one field.

## Chains Argus reads

Argus already has keyless RPC for Ethereum and Base, which is where V4 is
read. Avalanche, Arc, and Tempo are on the V4 API but are outside the
wallet chains this app scans.

## Rates

On chain, the hub `getAssetDrawnRate(assetId)` is the base borrow rate in ray.
The user's effective borrow rate is that base times `(1 + riskPremium)`, and
`getUserAccountData` word 0 is the risk premium in BPS. Supply APY is the
drawn rate times utilization times `(1 - liquidityFee)`. Utilization uses
hub `getAsset`: liquidity, swept, drawn shares, and the drawn index. The ray
figure is an APR. The card shows the compounded APY, which is what Aave's
API reports. For the test wallet on 2027-01-01 the USDT base APR was about
4.17 percent and the APY about 4.26 percent, with a zero risk premium.

When the chain read fails, the public V4 API `userPositions` fields
`netSupplyApy`, `netBorrowApy`, and `riskPremium` fill the same card. The
card keeps the existing notice that the figures came from Aave's public API.

Health bands: above 2.0 Comfortable, 1.5 through 2.0 Watch, below 1.5 At risk.
Liquidation is at 1.0. The card headline is the uniform collateral drop that
reaches liquidation. Per-asset prices stay behind a disclosure, because one
asset can fall a long way while the other collateral still covers the debt.

## Labels

V4 loans are labeled `Aave V4, Main` (spoke name). The ledger key is
`Aave V4 Ethereum, Main, <spoke address> · <wallet>` so two spokes never
share an account. V3 loans keep the existing `Aave Ethereum` key.
