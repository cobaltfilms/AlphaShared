import Foundation

// MARK: - 3x3 linear algebra for colour transforms
//
// Everything the colour pipeline needs is a 3x3 matrix over linear light:
// RGB->XYZ, XYZ->RGB, and the chromatic adaptation matrix that sits between
// them. Storing them row-major in a plain array keeps the type Equatable and
// Sendable for free; the hot loop pulls the nine values out into locals once
// per frame, so the array indirection never shows up in a profile.

public struct Matrix3x3: Equatable, Sendable {

    /// Row-major, nine entries: `[r0c0, r0c1, r0c2, r1c0, ...]`.
    public let values: [Double]

    public init(_ values: [Double]) {
        precondition(values.count == 9, "Matrix3x3 needs exactly 9 values")
        self.values = values
    }

    public init(rows r0: (Double, Double, Double),
                _ r1: (Double, Double, Double),
                _ r2: (Double, Double, Double)) {
        self.init([r0.0, r0.1, r0.2, r1.0, r1.1, r1.2, r2.0, r2.1, r2.2])
    }

    public subscript(row: Int, column: Int) -> Double {
        values[row * 3 + column]
    }

    public static let identity = Matrix3x3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    /// Diagonal matrix — the shape a von-Kries-style adaptation takes in cone
    /// response space.
    public static func diagonal(_ a: Double, _ b: Double, _ c: Double) -> Matrix3x3 {
        Matrix3x3([a, 0, 0, 0, b, 0, 0, 0, c])
    }

    /// `self * other` (this matrix applied *after* `other`).
    public func multiplied(by other: Matrix3x3) -> Matrix3x3 {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                var sum = 0.0
                for k in 0..<3 { sum += self[r, k] * other[k, c] }
                out[r * 3 + c] = sum
            }
        }
        return Matrix3x3(out)
    }

    public func apply(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (self[0, 0] * v.0 + self[0, 1] * v.1 + self[0, 2] * v.2,
         self[1, 0] * v.0 + self[1, 1] * v.1 + self[1, 2] * v.2,
         self[2, 0] * v.0 + self[2, 1] * v.1 + self[2, 2] * v.2)
    }

    public var determinant: Double {
        self[0, 0] * (self[1, 1] * self[2, 2] - self[1, 2] * self[2, 1])
      - self[0, 1] * (self[1, 0] * self[2, 2] - self[1, 2] * self[2, 0])
      + self[0, 2] * (self[1, 0] * self[2, 1] - self[1, 1] * self[2, 0])
    }

    /// nil for a singular matrix. Every matrix this module builds from real
    /// primaries is invertible, so callers treat nil as a programming error.
    public var inverted: Matrix3x3? {
        let det = determinant
        guard abs(det) > 1e-12 else { return nil }
        let invDet = 1.0 / det
        var out = [Double](repeating: 0, count: 9)
        out[0] =  (self[1, 1] * self[2, 2] - self[1, 2] * self[2, 1]) * invDet
        out[1] = -(self[0, 1] * self[2, 2] - self[0, 2] * self[2, 1]) * invDet
        out[2] =  (self[0, 1] * self[1, 2] - self[0, 2] * self[1, 1]) * invDet
        out[3] = -(self[1, 0] * self[2, 2] - self[1, 2] * self[2, 0]) * invDet
        out[4] =  (self[0, 0] * self[2, 2] - self[0, 2] * self[2, 0]) * invDet
        out[5] = -(self[0, 0] * self[1, 2] - self[0, 2] * self[1, 0]) * invDet
        out[6] =  (self[1, 0] * self[2, 1] - self[1, 1] * self[2, 0]) * invDet
        out[7] = -(self[0, 0] * self[2, 1] - self[0, 1] * self[2, 0]) * invDet
        out[8] =  (self[0, 0] * self[1, 1] - self[0, 1] * self[1, 0]) * invDet
        return Matrix3x3(out)
    }

    /// Largest absolute element-wise difference — used by the tests to compare
    /// against published reference matrices.
    public func maximumDifference(from other: Matrix3x3) -> Double {
        zip(values, other.values).map { abs($0 - $1) }.max() ?? 0
    }
}
