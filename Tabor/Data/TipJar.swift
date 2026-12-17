import Foundation
import Observation
import StoreKit

/// Tips through the App Store, which pay for the live-data server. Any of them makes you a
/// supporter (a heart on ME). The 4.99 one is a one-off unlock that stays on the Apple account;
/// the bigger two can be given again and again, and still show up in the purchase history
/// (SKIncludeConsumableInAppPurchaseHistory), so supporter comes back after a reinstall too.
@MainActor @Observable
final class TipJar {
    static let shared = TipJar()

    static let supporterID = "com.filipmanikowski.tabor.supporter"
    static let ids = [supporterID, "com.filipmanikowski.tabor.tip", "com.filipmanikowski.tabor.tip.big"]
    /// Remembered so the heart shows at once, before StoreKit answers.
    private static let supporterKey = "supporter"
    private static let bigSupporterKey = "bigSupporter"

    enum Outcome { case thanks, pending, cancelled, failed }

    /// Cheapest first.
    private(set) var products: [Product] = []
    private(set) var loadFailed = false
    /// The product being bought right now.
    private(set) var buying: String?
    /// Any tip on this account that wasn't refunded.
    private(set) var tipped = UserDefaults.standard.bool(forKey: supporterKey) {
        didSet { UserDefaults.standard.set(tipped, forKey: Self.supporterKey) }
    }

    /// Debug builds count as a supporter (heart and icons): the sandbox can't sell a tip until
    /// the paid-apps agreement is active. TestFlight and the App Store need a real tip.
    var isSupporter: Bool {
        #if DEBUG
        true
        #else
        tipped
        #endif
    }
    /// Either of the bigger two tips, which also unlock the holographic icon.
    private(set) var tippedBig = UserDefaults.standard.bool(forKey: bigSupporterKey) {
        didSet { UserDefaults.standard.set(tippedBig, forKey: Self.bigSupporterKey) }
    }
    var isBigSupporter: Bool {
        #if DEBUG
        true
        #else
        tippedBig
        #endif
    }
    /// The one-off unlock, which can't be bought twice.
    private(set) var ownsSupporter = false
    private var listening = false

    private init() {}

    /// At launch: picks up tips finished elsewhere (Ask to Buy, another device, a refund).
    func start() {
        guard !listening else { return }
        listening = true
        Task.detached {
            for await update in Transaction.updates {
                if case .verified(let t) = update { await t.finish() }
                await TipJar.shared.refresh()
            }
        }
        Task { await refresh() }
    }

    func load() async {
        guard products.isEmpty else { return }
        do {
            products = try await Product.products(for: Self.ids).sorted { $0.price < $1.price }
            loadFailed = products.isEmpty
        } catch {
            loadFailed = true
        }
    }

    func buy(_ product: Product) async -> Outcome {
        buying = product.id
        defer { buying = nil }
        do {
            switch try await product.purchase() {
            case .success(.verified(let t)):
                await t.finish()
                await refresh()
                return .thanks
            case .success(.unverified): return .failed
            case .pending: return .pending
            case .userCancelled: return .cancelled
            @unknown default: return .failed
            }
        } catch {
            return .failed
        }
    }

    enum RestoreOutcome { case done, cancelled, failed }

    /// For a new phone: asks the App Store for the account's purchases again. Cancelling the
    /// Apple Account prompt throws too, and must not end in a "thank you" (#69).
    func restore() async -> RestoreOutcome {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .failed
        }
        await refresh()
        return .done
    }

    /// Supporter if any tip on this account wasn't refunded. An empty history (offline, not
    /// synced yet) keeps what we knew; only a refund takes the heart away.
    func refresh() async {
        var any = false, unlock = false, big = false, refunded = false
        for await result in Transaction.all {
            guard case .verified(let t) = result, Self.ids.contains(t.productID) else { continue }
            if t.revocationDate != nil { refunded = true; continue }
            any = true
            if t.productID == Self.supporterID { unlock = true } else { big = true }
        }
        if any || refunded {
            tipped = any
            tippedBig = big
        }
        ownsSupporter = unlock
    }
}
