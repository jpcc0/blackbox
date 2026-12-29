#if TESTS
import AppKit

func runTests() {
    if CommandLine.arguments.contains("--record") { runWorkflow(true); return }
    if CommandLine.arguments.contains("--reopen") { runWorkflow(false); return }
    DispatchQueue.global(qos:.userInitiated).async {
        let root = home.appendingPathComponent("tests")
        do {
            try files.createDirectory(at:root,withIntermediateDirectories:true)
            if CommandLine.arguments.contains("--benchmark") { try benchmark(root) }
            else {
                try coreTests(root)
                try adapterTests(root)
                try testMissingFields(root)
                try collectorBridge(root)
                try DispatchQueue.main.sync {
                    try runSetupTests()
                    print("PASS native preview, saved profiles and opt-in")
                    try exportTests(root)
                }
            }
            print("PASS Blackbox")
            exit(0)
        } catch {
            fputs("FAIL • \(error)\n",stderr); exit(1)
        }
    }
}

func plotBenchmark(_ s: Archive) {
    DispatchQueue.main.sync {
        let owner = Desk()
        owner.install(s)
        let canvas = Plot(frame:NSRect(x:0,y:0,width:1200,height:720))
        canvas.desk = owner
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1200,pixelsHigh:720,bitsPerSample:8,
                                 samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let g = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = g
        defer { NSGraphicsContext.restoreGraphicsState() }
        var times = [Double]()
        for i in 0..<61 {
            autoreleasepool {
                let start = monotonic()
                owner.seek(150*Double(i))
                canvas.draw(canvas.bounds)
                if i != 0 { times.append((monotonic()-start)*1000) }
            }
        }
        times.sort()
        print("Native four-lane plot draw to 1200 × 720 bitmap, 60 seeks • p50 \(decimal(times[29],3)) ms · p95 \(decimal(times[56],3)) ms")
    }
}
#endif
