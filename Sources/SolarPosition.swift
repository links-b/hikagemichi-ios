import Foundation

/// 太陽の位置（NOAA Solar Calculator と同じ式）。
/// altitude: 地平線からの角度（度）。azimuth: 北を0として時計回り（度）。
struct SolarPosition {
    let altitudeDeg: Double
    let azimuthDeg: Double

    static func at(date: Date, latitude: Double, longitude: Double) -> SolarPosition {
        // ユリウス日
        let jd = date.timeIntervalSince1970 / 86400.0 + 2440587.5
        let jc = (jd - 2451545.0) / 36525.0

        func rad(_ d: Double) -> Double { d * .pi / 180 }
        func deg(_ r: Double) -> Double { r * 180 / .pi }

        let gmls = (280.46646 + jc * (36000.76983 + jc * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let gmas = 357.52911 + jc * (35999.05029 - 0.0001537 * jc)
        let eccent = 0.016708634 - jc * (0.000042037 + 0.0000001267 * jc)
        let seqCent = sin(rad(gmas)) * (1.914602 - jc * (0.004817 + 0.000014 * jc))
            + sin(rad(2 * gmas)) * (0.019993 - 0.000101 * jc)
            + sin(rad(3 * gmas)) * 0.000289
        let trueLong = gmls + seqCent
        let omega = 125.04 - 1934.136 * jc
        let appLong = trueLong - 0.00569 - 0.00478 * sin(rad(omega))

        let meanObliq = 23 + (26 + ((21.448 - jc * (46.815 + jc * (0.00059 - jc * 0.001813)))) / 60) / 60
        let obliqCorr = meanObliq + 0.00256 * cos(rad(omega))

        let declin = deg(asin(sin(rad(obliqCorr)) * sin(rad(appLong))))

        let y = pow(tan(rad(obliqCorr / 2)), 2)
        let eqTime = 4 * deg(y * sin(2 * rad(gmls))
            - 2 * eccent * sin(rad(gmas))
            + 4 * eccent * y * sin(rad(gmas)) * cos(2 * rad(gmls))
            - 0.5 * y * y * sin(4 * rad(gmls))
            - 1.25 * eccent * eccent * sin(2 * rad(gmas)))

        // その日の UTC 0時からの分
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let startOfUTCDay = cal.startOfDay(for: date)
        let minutesUTC = date.timeIntervalSince(startOfUTCDay) / 60.0

        var trueSolarTime = (minutesUTC + eqTime + 4 * longitude).truncatingRemainder(dividingBy: 1440)
        if trueSolarTime < 0 { trueSolarTime += 1440 }

        var hourAngle = trueSolarTime / 4 - 180
        if hourAngle < -180 { hourAngle += 360 }

        let zenith = deg(acos(
            min(1, max(-1,
                sin(rad(latitude)) * sin(rad(declin))
                + cos(rad(latitude)) * cos(rad(declin)) * cos(rad(hourAngle))))))
        let altitude = 90 - zenith

        var azimuth: Double
        if abs(hourAngle) > 0.0001 {
            let denom = cos(rad(latitude)) * sin(rad(zenith))
            let c = min(1, max(-1,
                (sin(rad(latitude)) * cos(rad(zenith)) - sin(rad(declin))) / (denom == 0 ? 1e-9 : denom)))
            azimuth = deg(acos(c))
            azimuth = hourAngle > 0 ? (azimuth + 180).truncatingRemainder(dividingBy: 360)
                                    : (540 - azimuth).truncatingRemainder(dividingBy: 360)
        } else {
            azimuth = latitude > declin ? 180 : 0
        }
        return SolarPosition(altitudeDeg: altitude, azimuthDeg: azimuth)
    }
}
