// SPDX-License-Identifier: GPL-3.0-or-later

extension Int64 {
    /// Taşmayan toplama (bkz. .agents/rules/math_rules.md).
    public func saturatingAdding(_ other: Int64) -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        guard overflow else { return sum }
        return other > 0 ? .max : .min
    }
}

extension Sequence where Element == Int64 {
    public func saturatingSum() -> Int64 { reduce(0) { $0.saturatingAdding($1) } }
}
