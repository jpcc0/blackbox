import Foundation

/// Exercise the same preview lifecycle as the sheet, including a real file
/// adapter. The test runner isolates preferences in a project-local directory.
func runSetupTests() throws {
    guard Thread.isMainThread, let testHome = ProcessInfo.processInfo.environment["BLACKBOX_HOME"],
          !testHome.isEmpty else { throw Problem("Run setup tests on main with BLACKBOX_HOME set.") }
    let demo = PreviewModel(demo: true)
    demo.simulate(4.5)
    guard demo.count == 451, demo.frames.count == 300, demo.frames.last?.seq == 450,
          demo.available.count == 6, demo.signal == "Accel X" else { throw Problem("Preview ring mismatch.") }
    demo.simulate(0.1)
    guard demo.count == 11, demo.save()?.endpoint == "blackbox:simulator",
          !demo.working else { throw Problem("Preview rewind or simulator handoff failed.") }

    let preview = PreviewModel(demo: false)
    let file = URL(fileURLWithPath: "Tests/Fixtures/receiver.nmea")
    preview.load(SourceProfile.file(file))
    preview.preview()
    defer { preview.stop() }
    let deadline = Date(timeIntervalSinceNow: 3)
    while Date() < deadline && preview.count < 4 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    guard preview.count == 4, preview.available.contains("Fix"), preview.error.isEmpty,
          preview.frames.allSatisfy({ $0.raw == nil && $0.values["Latitude"] == nil && $0.values["Longitude"] == nil }),
          preview.frames[2].flags.contains("invalid fix") else {
        throw Problem("File preview failed or exposed coordinates. " + preview.error)
    }
    preview.choose(.udp)
    preview.profile.endpoint = "0.0.0.0:7999"
    // Validate only. A failed safeguard must never open a network interface in a test.
    guard (try? preview.profile.validate()) == nil else { throw Problem("Preview bypassed network opt-in.") }

    preview.choose(.http)
    preview.profile.endpoint = "https://sensor.example/data"
    preview.profile.name = UUID().uuidString
    preview.apply("Temperature")
    guard let saved = preview.save() else { throw Problem("Profile save failed. " + preview.error) }
    defer { try? ProfileStore.removeProfile(saved) }
    let damaged = URL(fileURLWithPath: testHome)
        .appendingPathComponent("Profiles")
        .appendingPathComponent(UUID().uuidString + ".json")
    try Data("{".utf8).write(to: damaged)
    defer { try? files.removeItem(at: damaged) }
    let reopened = PreviewModel(demo: false)
    guard !reopened.error.isEmpty else { throw Problem("Damaged profile was not reported.") }
    guard let match = reopened.profiles.first(where: { $0.id == saved.id }), match == saved else {
        throw Problem("Profile round trip failed.")
    }
    reopened.load(match)
    guard reopened.editingSaved, !reopened.endpointChanged else { throw Problem("Profile not recognized.") }
    reopened.profile.endpoint = "https://another.example/data"
    guard reopened.endpointChanged else { throw Problem("Credentials could be reused across endpoints.") }
}
