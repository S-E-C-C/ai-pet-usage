import Foundation

// Checked arithmetic:token 數與金額的受檢值型別。
//
// 兩型共用的規則:
//   1. 有效值 = 非負(實數另須有限)。負值、整數溢位、NaN、±Infinity 都是無效。
//   2. 無效沿加法傳播:不飽和、不截斷、不以 0 取代。
//   3. 沒有通往 Int / Double 的隱含轉換;唯一出口是 `value`(Optional),呼叫端必須處理無效。
//   4. 排序上「無效 > 任何有效值」:`> 0`、`== 0` 這類「有沒有用量」的判斷不會把無效當成零。
// 有效值的加法與原本的 Int / Double 逐位元相同;大小同為 8 bytes,每事件的常駐記憶體不變。

/// 非負受檢整數(token 數、份額配額)。
public struct CheckedInt: Hashable, Comparable, Codable, Sendable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    /// 負值原樣保留:舊帳本列若含負值,重新編碼仍得到原本的 bytes。
    let raw: Int

    public init(_ n: Int) { raw = n }
    public init(integerLiteral n: Int) { raw = n }

    public static let invalid = CheckedInt(.min)
    /// 無效值在所有介面的顯示字樣(單一出處;文字由 owner 決定)。
    public static let invalidLabel = "invalid"

    public var isValid: Bool { raw >= 0 }
    public var value: Int? { isValid ? raw : nil }
    public var description: String { isValid ? String(raw) : Self.invalidLabel }

    public static func + (a: CheckedInt, b: CheckedInt) -> CheckedInt {
        let (sum, overflow) = a.raw.addingReportingOverflow(b.raw)
        return a.isValid && b.isValid && !overflow ? CheckedInt(sum) : .invalid
    }

    public static func += (a: inout CheckedInt, b: CheckedInt) { a = a + b }

    /// 以無號位元樣式比較:負值大於所有非負值 ⇒ 無效排在最後,且與 `==` 一致(全序)。
    public static func < (a: CheckedInt, b: CheckedInt) -> Bool {
        UInt(bitPattern: a.raw) < UInt(bitPattern: b.raw)
    }

    public init(from decoder: Decoder) throws {
        raw = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

/// 非負且有限的受檢實數(USD 金額、每小時速率)。
public struct CheckedDouble: Hashable, Comparable, Codable, Sendable, ExpressibleByFloatLiteral,
                             ExpressibleByIntegerLiteral, CustomStringConvertible {
    let raw: Double

    public init(_ d: Double) { raw = d }
    public init(floatLiteral d: Double) { raw = d }
    public init(integerLiteral n: Int) { raw = Double(n) }

    public static let invalid = CheckedDouble(.nan)

    /// −0.0 是零,不是負值。
    public var isValid: Bool { raw.isFinite && raw >= 0 }
    public var value: Double? { isValid ? raw : nil }
    public var description: String { isValid ? String(raw) : CheckedInt.invalidLabel }

    public static func + (a: CheckedDouble, b: CheckedDouble) -> CheckedDouble {
        a.isValid && b.isValid ? CheckedDouble(a.raw + b.raw) : .invalid   // 溢位成 +inf ⇒ isValid 為 false
    }

    public static func += (a: inout CheckedDouble, b: CheckedDouble) { a = a + b }

    /// 所有無效值彼此相等、且大於任何有效值(NaN 不得破壞相等與排序)。
    public static func == (a: CheckedDouble, b: CheckedDouble) -> Bool { a.order == b.order }
    public static func < (a: CheckedDouble, b: CheckedDouble) -> Bool { a.order < b.order }
    public func hash(into hasher: inout Hasher) { hasher.combine(order) }
    private var order: Double { value ?? .infinity }

    public init(from decoder: Decoder) throws {
        raw = try decoder.singleValueContainer().decode(Double.self)
    }

    /// NaN / ±Infinity 由 JSONEncoder 拒絕(throw),不會寫成看似合法的數字。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

/// provider 來源的原始數值在進入帳本或限額引擎之前的合法範圍。範圍外 = 無效紀錄:計入 parseErrors,
/// 不截斷、不以 0 取代、不推進累計基準。
public enum SourceValue {
    public struct Invalid: Error {}

    /// 單一計數值的上界:2^53,JSON 數字可精確表示的整數範圍。
    public static let maxCount = 1 << 53

    /// 缺值(nil)不在此判斷:沿用各 adapter 既有的缺值語意。
    public static func isValidCount(_ n: Int?) -> Bool {
        n.map { $0 >= 0 && $0 <= maxCount } ?? true
    }

    /// provider 回報的使用百分比。超過 100 仍屬有效(顯示端既有的 100% 天花板),負值與非有限值無效。
    public static func isValidPercent(_ p: Double) -> Bool { p.isFinite && p >= 0 }

    /// 由來源數值換算出的時刻;不在 1970-01-01…9999-12-31 之內(含 NaN / ±Infinity)→ nil。
    /// 超出範圍的時刻存檔後不一定讀得回來:帳本列變成 raw-only,遠古時刻更會讓整份限額狀態檔無法解碼。
    public static func date(_ d: Date) -> Date? {
        (0...253_402_300_799).contains(d.timeIntervalSince1970) ? d : nil
    }
}
