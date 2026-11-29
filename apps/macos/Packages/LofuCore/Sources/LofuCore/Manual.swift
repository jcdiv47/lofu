import Foundation

/// The manual order (apps/reader/lib/manual.ts and `slotBetween` in prefs.ts).
public enum Manual {
  /// The least room between two places, below which a stretch is spaced out again.
  static let room = 1e-3

  /// A bookmark's place in the manual order (servers before it sent none: minus the save time).
  public static func key(_ b: Bookmark) -> Double {
    b.sort ?? -(b.createdDate.timeIntervalSince1970 * 1000).rounded()
  }

  /// Where a bookmark dropped between `prev` and `next` goes: their midpoint,
  /// or a step past an end. Nil when the two are too close for a number between.
  public static func slotBetween(_ prev: Bookmark?, _ next: Bookmark?) -> Double? {
    switch (prev, next) {
    case (nil, nil): return nil
    case (nil, let n?): return key(n) - 1024
    case (let p?, nil): return key(p) + 1024
    case (let p?, let n?):
      let a = key(p)
      let b = key(n)
      let mid = a + (b - a) / 2
      return mid > a && mid < b ? mid : nil
    }
  }

  public struct Place: Equatable, Sendable {
    public var id: String
    public var sort: Double
    public init(id: String, sort: Double) {
      self.id = id
      self.sort = sort
    }
  }

  /// The new places a drop of `b` at `index` of `order` (without it) gives:
  /// one change at the midpoint, or, when its neighbours are too close, the
  /// smallest stretch around it with room spaced out evenly.
  public static func placesFor(_ b: Bookmark, order: [Bookmark], index: Int) -> [Place] {
    let at = max(0, min(order.count, index))
    let prev = at > 0 ? order[at - 1] : nil
    let next = at < order.count ? order[at] : nil
    if let sort = slotBetween(prev, next) {
      return sort == key(b) ? [] : [Place(id: b.id, sort: sort)]
    }
    var list = order
    list.insert(b, at: at)
    let keys = list.map(key)
    var lo = at
    var hi = at
    func fits() -> Bool {
      guard lo > 0, hi < list.count - 1 else { return true }
      let below = keys[lo - 1]
      let above = keys[hi + 1]
      return (above - below) / Double(hi - lo + 2) > room
    }
    while !fits() {
      if lo > 0 { lo -= 1 }
      if !fits() && hi < list.count - 1 { hi += 1 }
    }
    let below: Double? = lo > 0 ? keys[lo - 1] : nil
    let above: Double? = hi < list.count - 1 ? keys[hi + 1] : nil
    let n = hi - lo + 1
    let step: Double
    if let below, let above { step = (above - below) / Double(n + 1) } else { step = 1024 }
    let first: Double
    if let below { first = below + step } else if let above { first = above - Double(n) * step } else { first = 0 }
    var out: [Place] = []
    for k in 0..<n {
      let x = list[lo + k]
      let s = first + Double(k) * step
      if key(x) != s { out.append(Place(id: x.id, sort: s)) }
    }
    return out
  }
}
