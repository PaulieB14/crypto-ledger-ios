import Foundation

/// aTokens and debt tokens of lending positions the app has read.
///
/// The wallet import hides these because they are the loan, not extra
/// holdings. Remembering them keeps them hidden when a later read of the same
/// loan fails. Pure Foundation so the SwiftPM test in Tests/LoanHealth covers
/// it. `Lending` keeps thin wrappers over this type.
enum ReceiptTokenStore {

    /// Current format: `chain:contract`, lowercased. A contract address means
    /// nothing off its chain.
    static let key = "argus.loans.receiptTokens.v2"
    /// Format before 1.0.7: bare lowercased contract addresses with no chain.
    static let legacyKey = "argus.loans.receiptTokens"

    private static let lock = NSLock()

    static func scopedKey(chain: String, contract: String) -> String {
        "\(chain.lowercased()):\(contract.lowercased())"
    }

    /// True when a scanned holding is a remembered or just-read receipt token.
    /// `blocked` holds scoped keys. The same helper serves the priced and the
    /// unpriced import paths, so they cannot disagree about the key format.
    static func isBlocked(chain: String, contract: String, in blocked: Set<String>) -> Bool {
        blocked.contains(scopedKey(chain: chain, contract: contract))
    }

    /// Everything remembered, as scoped keys. Folds in the pre-1.0.7 list the
    /// first time it is seen.
    static func known(defaults: UserDefaults = .standard, legacyChains: [String] = defaultLegacyChains) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return migrateLocked(defaults: defaults, legacyChains: legacyChains)
    }

    /// Serialized read-modify-write: Aave and Spark markets finish at the same
    /// time, and an unguarded union let the last writer drop the others' tokens.
    static func remember(_ tokens: [String], chain: String, defaults: UserDefaults = .standard,
                         legacyChains: [String] = defaultLegacyChains) {
        guard !tokens.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let existing = migrateLocked(defaults: defaults, legacyChains: legacyChains)
        let all = existing.union(tokens.map { scopedKey(chain: chain, contract: $0) })
        guard all != existing else { return }
        defaults.set(Array(all).sorted(), forKey: key)
    }

    /// Chains with an Aave-style market. The old list had no chain, so each
    /// old address is blocked on all of these, which is what 1.0.6 did. The
    /// next successful read adds the exact chain; the extra entries are
    /// harmless because a receipt token address is unique to its deployment.
    static let defaultLegacyChains = [
        "ethereum", "base", "arbitrum", "optimism", "polygon",
        "gnosis", "scroll", "celo", "zksync",
    ]

    private static func migrateLocked(defaults: UserDefaults, legacyChains: [String]) -> Set<String> {
        var all = Set(defaults.stringArray(forKey: key) ?? [])
        guard let legacy = defaults.stringArray(forKey: legacyKey) else { return all }
        for address in legacy {
            let a = address.lowercased()
            guard a.hasPrefix("0x"), a.count == 42 else { continue }
            for chain in legacyChains { all.insert(scopedKey(chain: chain, contract: a)) }
        }
        defaults.set(Array(all).sorted(), forKey: key)
        defaults.removeObject(forKey: legacyKey)
        return all
    }
}

/// Aave's public API `reserve` query, which names a reserve's aToken and
/// debt token. Used to fill `representedTokens` when the chain read failed.
enum AaveReserveTokens {

    static func isAddress(_ s: String) -> Bool {
        guard s.hasPrefix("0x"), s.count == 42 else { return false }
        return s.dropFirst(2).allSatisfy { $0.isHexDigit }
    }

    /// One batched query, one alias per underlying. Addresses are checked to
    /// be plain hex before they are placed in the text, so nothing else can
    /// end up in the query.
    static func query(underlyings: [String]) -> String? {
        let unique = Array(Set(underlyings.map { $0.lowercased() })).sorted()
        guard !unique.isEmpty, unique.allSatisfy(isAddress) else { return nil }
        let fields = unique.enumerated().map { i, a in
            "r\(i): reserve(request: { market: $m, underlyingToken: \"\(a)\", chainId: $c }) { aToken { address } vToken { address } }"
        }.joined(separator: "\n  ")
        return "query($m: EvmAddress!, $c: ChainId!) {\n  \(fields)\n}"
    }

    /// aToken and vToken addresses (lowercased) from the response's `data`.
    /// A reserve the API did not return contributes nothing.
    static func parse(_ data: [String: Any]) -> [String] {
        var out: [String] = []
        for (_, value) in data {
            guard let reserve = value as? [String: Any] else { continue }
            for field in ["aToken", "vToken"] {
                if let token = reserve[field] as? [String: Any],
                   let address = token["address"] as? String, isAddress(address) {
                    out.append(address.lowercased())
                }
            }
        }
        return Array(Set(out)).sorted()
    }
}
