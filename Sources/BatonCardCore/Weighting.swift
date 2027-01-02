import Foundation

public enum WeightingError: Error, LocalizedError, Equatable {
    case tooFewFamily
    case negativeFriends
    case tooManyShares(Int)

    public var errorDescription: String? {
        switch self {
        case .tooFewFamily: return "You need at least 2 trustees in the inner circle."
        case .negativeFriends: return "The number of outer-circle trustees isn’t right."
        case .tooManyShares(let n): return "That’s too many trustees for one vault. (\(n) shares, 255 at most)"
        }
    }
}

public struct BatonWeights: Sendable, Equatable {
    public let threshold: Int
    public let familyShares: Int
    public let friendShares: Int
    public let total: Int
}

public struct CircleGroupCount: Sendable, Equatable {
    public let family: Int
    public let friends: Int
}

/// Weighting rule: any 2 inner-circle (family) holders, OR 1 inner-circle + 2 outer-circle
/// (friend) holders, can reconstruct. Exact port of batonkey/cards/lib/weighting.js.
public enum BatonWeighting {
    public static let maxShares = 255

    public static func computeWeights(family: Int, friends: Int) throws -> BatonWeights {
        guard family >= 2 else { throw WeightingError.tooFewFamily }
        guard friends >= 0 else { throw WeightingError.negativeFriends }
        let threshold = max(4, friends + 1)
        let familyShares = threshold - 2
        let total = family * familyShares + friends
        guard total <= maxShares else { throw WeightingError.tooManyShares(total) }
        return BatonWeights(threshold: threshold, familyShares: familyShares, friendShares: 1, total: total)
    }

    public static func satisfiesRule(_ w: BatonWeights, family: Int, friends: Int) -> Bool {
        family * w.familyShares + friends * w.friendShares >= w.threshold
    }

    public static func allowedByRule(family: Int, friends: Int) -> Bool {
        family >= 2 || (family >= 1 && friends >= 2)
    }

    private static func allGroups(family F: Int, friends R: Int) -> [CircleGroupCount] {
        var out: [CircleGroupCount] = []
        out.reserveCapacity((F + 1) * (R + 1))
        for f in 0...F {
            for r in 0...R {
                out.append(CircleGroupCount(family: f, friends: r))
            }
        }
        return out
    }

    public static func minimalAllowedGroups(family F: Int, friends R: Int) -> [CircleGroupCount] {
        allGroups(family: F, friends: R).filter { g in
            allowedByRule(family: g.family, friends: g.friends) &&
            (g.family == 0 || !allowedByRule(family: g.family - 1, friends: g.friends)) &&
            (g.friends == 0 || !allowedByRule(family: g.family, friends: g.friends - 1))
        }
    }

    public static func maximalForbiddenGroups(family F: Int, friends R: Int) -> [CircleGroupCount] {
        allGroups(family: F, friends: R).filter { g in
            !allowedByRule(family: g.family, friends: g.friends) &&
            (g.family == F || allowedByRule(family: g.family + 1, friends: g.friends)) &&
            (g.friends == R || allowedByRule(family: g.family, friends: g.friends + 1))
        }
    }
}
