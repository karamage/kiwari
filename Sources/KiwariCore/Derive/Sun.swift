import Foundation

/// Solar position, good to a fraction of a degree. Enough for shadow studies.
public enum Sun {
    /// Unit vector towards the sun in model space (Z up). `north` is the model angle of true north, degrees CCW from +X.
    public static func direction(latitude: Double, longitude: Double, north: Double, date: Date) -> Vec3 {
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545.0, rad = Double.pi / 180
        let g = (357.529 + 0.98560028 * d) * rad, q = 280.459 + 0.98564736 * d
        let L = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad, e = (23.439 - 0.00000036 * d) * rad
        let ra = atan2(cos(e) * sin(L), cos(L)), dec = asin(sin(e) * sin(L))
        let gmst = (18.697374558 + 24.06570982441908 * d).truncatingRemainder(dividingBy: 24) * 15 * rad
        let h = gmst + longitude * rad - ra, lat = latitude * rad
        let up = sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(h)
        let east = -cos(dec) * sin(h), northward = cos(lat) * sin(dec) - sin(lat) * cos(dec) * cos(h)
        let n = Vec2.polar(north * rad), ea = -n.left
        return Vec3(n * northward + ea * east, up).normalized
    }
    /// Local solar-ish time at a site: `hour` is clock time in the zone nearest its longitude.
    public static func date(month: Int, day: Int, hour: Double, longitude: Double, year: Int = 2026) -> Date {
        var c = DateComponents(); c.year = year; c.month = month; c.day = day; c.timeZone = TimeZone(identifier: "UTC")
        let zone = (longitude / 15).rounded()
        return (Calendar(identifier: .gregorian).date(from: c) ?? Date()).addingTimeInterval((hour - zone) * 3600)
    }
}
