import Foundation

enum Bench {
    static let start = Date(timeIntervalSince1970: 1768478400)
    static let imu = "Motion IMU", gps = "Serial GPS", power = "Power rail", pi = "Pi • bench"
    static let names = [gps, imu, power, pi]
    static let markers = [
        Mark(time: 41.7, title: "Brief voltage dip", kind: "trigger", source: power, end: 42),
        Mark(time: 42, title: "GPS stream missing", kind: "gap", source: gps, end: 45),
        Mark(time: 45, title: "GPS recovered", source: gps)
    ]
    static func frames(_ tick: Int) -> [Frame] {
        let t = Double(tick)/100, x = t.truncatingRemainder(dividingBy: 90)
        func make(_ name: String, _ stride: Int, _ fields: [(String, Double, String)]) -> Frame {
            var f = Frame(source:name, seq:Int64(tick/stride), values:[:], time:t,
                          stamp:String(tick*10), stampUnit:"ms since start", received:1000+t,
                          uncertainty:0.005, flags:"synthetic")
            for (k,v,u) in fields { f.values[k] = v; f.units[k] = u }
            return f
        }
        let wave = 0.12 + 0.16 * pow(sin(t*0.32), 4)
        let impact = 0.56 * exp(-pow((x-41.83)*8, 2))
        let a = sin(t*12) * wave + 0.04*cos(t*71) + impact
        var rows = [make(imu,1,[("Accel X",a,"g"),("Accel Y",wave*cos(t*13),"g"),
                                ("Accel Z",1+0.03*sin(t*35),"g"),("Gyro X",4*sin(t*3),"°/s"),
                                ("Gyro Y",6*cos(t*5),"°/s"),("Gyro Z",9*sin(t*0.25),"°/s")])]
        if tick % 10 == 0 {
            let volts = 5.04+0.025*sin(t*1.2)+0.009*cos(t*9) - 0.89*exp(-pow((x-41.7)*9,2))
            rows.append(make(power,10,[("Voltage",volts,"V"),("Temperature",23+0.05*t+0.2*sin(t/3),"°C")]))
        }
        if tick % 100 == 0 {
            rows.append(make(pi,100,[("CPU",25+7*sin(t/6)+4*cos(t*2.7),"%"),("Memory",38+t/25,"%")]))
            if !(42..<45).contains(x) {
                let r = t*0.069
                var f = make(gps,100,[("Speed",8+1.8*sin(t/4)+0.5*cos(t/1.7),"m/s"),
                    ("Altitude",108+2*cos(t/11),"m"),("Satellites",11,""),("HDOP",0.8,""),
                    ("Latitude",46+0.00082*sin(r)+0.00019*sin(r*3),"°"),
                    ("Longitude",-35+0.0015*cos(r)+0.00031*cos(r*2),"°")])
                f.labels = ["Fix":"3D"]
                f.seq -= 3*Int64(tick/9000 + (x >= 45 ? 1 : 0))
                rows.append(f)
            }
        }
        return rows
    }
}
