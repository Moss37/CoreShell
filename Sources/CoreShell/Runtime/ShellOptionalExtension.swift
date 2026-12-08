import Foundation

public extension Optional {
    /// 通用点语法兜底（惰性求值，替代 `a ?? b`）
    func or(_ fallback: @autoclosure () -> Wrapped) -> Wrapped {
        if let value = self { return value }
        return fallback()
    }

    /// 可选链式兜底（替代 `a ?? b` 且结果仍为可选）
    func orOptional(_ fallback: @autoclosure () -> Wrapped?) -> Wrapped? {
        if let value = self { return value }
        return fallback()
    }
}

public extension Optional where Wrapped: RangeReplaceableCollection {
    /// 替代 `str ?? ""`、`array ?? []`、`data ?? Data()`
    var orEmpty: Wrapped {
        if let value = self { return value }
        return Wrapped()
    }
}

public extension Optional where Wrapped == String {
    /// 去除首尾空白后若非空则返回，否则返回 fallback（替代 `str?.nonEmpty ?? fallback`）
    func nonEmpty(or fallback: @autoclosure () -> String) -> String {
        if let value = self {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fallback()
    }

    /// 去除首尾空白后若非空则返回，否则返回空串
    var nonEmptyOrEmpty: String {
        nonEmpty(or: "")
    }
}

public extension Optional where Wrapped == Bool {
    var orFalse: Bool { self == true }
    var orTrue: Bool { self != false }
}

public extension Optional where Wrapped: AdditiveArithmetic {
    var orZero: Wrapped {
        if let value = self { return value }
        return .zero
    }
}
